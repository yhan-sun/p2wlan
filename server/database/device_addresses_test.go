package database

import (
	"errors"
	"path/filepath"
	"strings"
	"testing"
)

func checkDeviceAddress(t *testing.T, device *Device, want string) {
	t.Helper()
	if device.VirtualIP != want {
		t.Fatalf("device %s has IP %s, want %s", device.ID, device.VirtualIP, want)
	}
}

func TestPersonalAddressPoolsAndSharedRoom(t *testing.T) {
	db := roomTestDB(t)
	a, b := roomTestUser(t, db, "addresses-a"), roomTestUser(t, db, "addresses-b")
	a1 := roomTestDevice(t, db, a, "default", "address-a1")
	a2 := roomTestDevice(t, db, a, "default", "address-a2")
	b1 := roomTestDevice(t, db, b, "default", "address-b1")
	checkDeviceAddress(t, a1, "10.20.0.1")
	checkDeviceAddress(t, a2, "10.20.0.2")
	checkDeviceAddress(t, b1, "10.20.0.1")
	b2, err := db.CreateDeviceWithOptions(b, "default", "address-b2", "Manual", "linux", "", "10.20.0.2", "")
	if err != nil {
		t.Fatal(err)
	}
	checkDeviceAddress(t, b2, "10.20.0.2")
	if err := db.UpdateDeviceVirtualIP(b2.ID, "10.20.0.1"); err == nil || !strings.Contains(err.Error(), "already assigned") {
		t.Fatalf("same-account duplicate was not rejected: %v", err)
	}
	if _, err := db.CreateDeviceWithOptions(a, "default", "address-a3", "Duplicate", "linux", "", "10.20.0.1", ""); err == nil || !strings.Contains(err.Error(), "already assigned") {
		t.Fatalf("same-account duplicate registration was not rejected: %v", err)
	}
	if allowed, err := db.DevicesMayCommunicate(a1.ID, b1.ID); err != nil || allowed {
		t.Fatalf("same IP must not allow cross-account communication: %v, %v", allowed, err)
	}
	visible, err := db.ListVisibleDevices(a, "default")
	if err != nil || len(visible) != 2 || visible[0].UserID != a || visible[1].UserID != a {
		t.Fatalf("unexpected personal peer list: %v, %v", visible, err)
	}

	room := roomTestRoom(t, db, a)
	if _, err := db.JoinRoom(b, room.Code, "safe-password", ""); err != nil {
		t.Fatal(err)
	}
	ra := roomTestDevice(t, db, a, room.ID, "address-ra")
	rb := roomTestDevice(t, db, b, room.ID, "address-rb")
	if ra.VirtualIP == rb.VirtualIP {
		t.Fatal("room members were assigned the same address")
	}
	if err := db.AssignRoomDeviceIP(a, room.ID, rb.ID, ra.VirtualIP); !errors.Is(err, ErrRoomIPConflict) {
		t.Fatalf("cross-account duplicate room address not rejected: %v", err)
	}
}

func TestPersonalAddressMigrationPreservesExistingDevices(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.sqlite")
	db, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = db.Close() }()
	a, b := roomTestUser(t, db, "legacy-a"), roomTestUser(t, db, "legacy-b")
	// Reproduce the legacy unique index on a populated database.
	if _, err := db.Exec(`DROP INDEX idx_devices_personal_ip;
		DROP INDEX idx_devices_shared_net_ip;
		CREATE UNIQUE INDEX idx_devices_net_ip ON devices(network_id, virtual_ip)`); err != nil {
		t.Fatal(err)
	}
	legacy, err := db.CreateDeviceWithOptions(a, "default", "legacy-address", "Old device", "linux", "", "10.20.0.27", "")
	if err != nil {
		t.Fatal(err)
	}

	reopen := func() {
		t.Helper()
		if err := db.Close(); err != nil {
			t.Fatal(err)
		}
		next, err := New(path)
		if err != nil {
			t.Fatal(err)
		}
		db = next
	}
	reopen()

	registered := roomTestDevice(t, db, a, "default", "legacy-address")
	if registered.ID != legacy.ID {
		t.Fatal("existing device identity changed during migration")
	}
	checkDeviceAddress(t, registered, "10.20.0.27")
	a1 := roomTestDevice(t, db, a, "default", "legacy-a-new")
	b1 := roomTestDevice(t, db, b, "default", "legacy-b-new")
	checkDeviceAddress(t, a1, "10.20.0.1")
	checkDeviceAddress(t, b1, "10.20.0.1")

	// Restart after duplicate IPs exist to ensure the old index stays gone.
	reopen()
	checkDeviceAddress(t, roomTestDevice(t, db, a, "default", "legacy-address"), "10.20.0.27")
	checkDeviceAddress(t, roomTestDevice(t, db, a, "default", "legacy-a-new"), "10.20.0.1")
	checkDeviceAddress(t, roomTestDevice(t, db, b, "default", "legacy-b-new"), "10.20.0.1")
}
