package database

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestAccountStatusMigrationDefaultsAndAtomicMultiDeviceRevocation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := raw.Exec(`CREATE TABLE users (
		id TEXT PRIMARY KEY,
		email TEXT UNIQUE NOT NULL,
		password_hash TEXT NOT NULL,
		created_at INTEGER NOT NULL
	); INSERT INTO users(id,email,password_hash,created_at) VALUES('legacy-user','legacy@example.test','hash',1);`); err != nil {
		t.Fatal(err)
	}
	if err := raw.Close(); err != nil {
		t.Fatal(err)
	}
	db, err := New(path)
	if err != nil {
		t.Fatalf("migrate legacy database: %v", err)
	}
	defer db.Close()
	legacy, err := db.GetUserByID("legacy-user")
	if err != nil {
		t.Fatal(err)
	}
	if legacy.Status != UserStatusActive || legacy.AuthEpoch != 0 {
		t.Fatalf("legacy defaults status=%q epoch=%d", legacy.Status, legacy.AuthEpoch)
	}
	if _, err := db.AdminAuditEvents(context.Background(), 10); err != nil {
		t.Fatalf("audit table migration: %v", err)
	}

	user, err := db.CreateUser("multi@example.test", "hash")
	if err != nil {
		t.Fatal(err)
	}
	creds := make([]*DeviceCredential, 0, 3)
	tokens := make([]string, 0, 3)
	deviceIDs := make([]string, 0, 3)
	for i := 0; i < 3; i++ {
		device, err := db.CreateDevice(user.ID, "default", "pub-"+string(rune('a'+i)), "device", "linux", "")
		if err != nil {
			t.Fatal(err)
		}
		cred, token, err := db.CreateDeviceCredential(device.ID, 3600)
		if err != nil {
			t.Fatal(err)
		}
		creds = append(creds, cred)
		tokens = append(tokens, token)
		deviceIDs = append(deviceIDs, device.ID)
	}

	results := make(chan error, 2)
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", AccountActionDisable)
			results <- err
		}()
	}
	wg.Wait()
	close(results)
	success, conflict := 0, 0
	for err := range results {
		switch {
		case err == nil:
			success++
		case errors.Is(err, ErrAccountStatusConflict):
			conflict++
		default:
			t.Fatalf("concurrent disable error: %v", err)
		}
	}
	if success != 1 || conflict != 1 {
		t.Fatalf("concurrent disable success=%d conflict=%d", success, conflict)
	}
	after, err := db.GetUserByID(user.ID)
	if err != nil || after.Status != UserStatusDisabled || after.AuthEpoch != 1 {
		t.Fatalf("disabled state: user=%+v err=%v", after, err)
	}
	for i := range creds {
		if _, _, err := db.ValidateDeviceCredential(tokens[i]); !errors.Is(err, ErrInvalidDeviceCredential) {
			t.Fatalf("old credential %d accepted after disable: %v", i, err)
		}
	}
	if err := db.RecordIssuedRelayTicket(context.Background(), "jti-after-disable", deviceIDs[0], creds[0].ID, user.ID, time.Now().Add(5*time.Minute).Unix()); !errors.Is(err, ErrInvalidDeviceCredential) {
		t.Fatalf("ticket record accepted for disabled account: %v", err)
	}
	if err := db.ValidateDeviceCredentialIdentity(deviceIDs[0], creds[0].ID); !errors.Is(err, ErrInvalidDeviceCredential) {
		t.Fatalf("credential identity accepted for disabled account: %v", err)
	}
	if _, _, err := db.CreateDeviceCredential(deviceIDs[0], 3600); !errors.Is(err, ErrInvalidDeviceCredential) {
		t.Fatalf("credential enrollment accepted for disabled account: %v", err)
	}
	snapshot, err := db.RelayRevocationSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	joined := strings.Join(snapshot.RevokedCredentialIDs, ",")
	for _, cred := range creds {
		if !strings.Contains(joined, cred.ID) {
			t.Fatalf("revocation feed missing credential %s: %v", cred.ID, snapshot.RevokedCredentialIDs)
		}
	}
	events, err := db.AdminAuditEvents(context.Background(), 10)
	if err != nil {
		t.Fatal(err)
	}
	disableEvents := 0
	for _, event := range events {
		if event.Action == "account.disable" && event.TargetID == user.ID && event.Actor == "operator-a" {
			disableEvents++
		}
	}
	if disableEvents != 1 {
		t.Fatalf("disabled audit count=%d events=%+v", disableEvents, events)
	}
	// A disabled account must be rejected even if a credential row is forced
	// back to active (defense in depth for rolling migrations/races).
	if _, err := db.Exec(`UPDATE device_credentials SET revoked=0 WHERE id=?`, creds[0].ID); err != nil {
		t.Fatal(err)
	}
	if _, _, err := db.ValidateDeviceCredential(tokens[0]); !errors.Is(err, ErrInvalidDeviceCredential) {
		t.Fatalf("disabled account credential accepted: %v", err)
	}
	if _, err := db.Exec(`UPDATE device_credentials SET revoked=1 WHERE id=?`, creds[0].ID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", AccountActionRestore); err != nil {
		t.Fatal(err)
	}
	restored, err := db.GetUserByID(user.ID)
	if err != nil || restored.Status != UserStatusActive || restored.AuthEpoch != 2 {
		t.Fatalf("restored state: user=%+v err=%v", restored, err)
	}
	for i := range creds {
		if _, _, err := db.ValidateDeviceCredential(tokens[i]); !errors.Is(err, ErrInvalidDeviceCredential) {
			t.Fatalf("old credential %d revived after restore: %v", i, err)
		}
	}
	if err := db.ValidateDeviceCredentialIdentity(deviceIDs[0], creds[0].ID); !errors.Is(err, ErrInvalidDeviceCredential) {
		t.Fatalf("old credential identity revived after restore: %v", err)
	}
	fresh, freshToken, err := db.CreateDeviceCredential(deviceIDs[0], 3600)
	if err != nil {
		t.Fatalf("new credential enrollment after restore: %v", err)
	}
	if err := db.ValidateDeviceCredentialIdentity(deviceIDs[0], fresh.ID); err != nil {
		t.Fatalf("new credential identity rejected after restore: %v", err)
	}
	if _, _, err := db.ValidateDeviceCredential(freshToken); err != nil {
		t.Fatalf("new credential rejected after restore: %v", err)
	}
}
