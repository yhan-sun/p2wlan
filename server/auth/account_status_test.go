package auth

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/yhan-sun/p2wlan/server/database"
)

func TestAccountStatusInvalidatesJWTAndLoginAcrossTransitions(t *testing.T) {
	db, err := database.New(filepath.Join(t.TempDir(), "account-status.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := NewService("account-status-test-secret", db)
	token, user, err := service.Register("status@example.test", "status-test-password")
	if err != nil {
		t.Fatal(err)
	}
	if user.Status != database.UserStatusActive {
		t.Fatalf("registered status=%q", user.Status)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionDisable); err != nil {
		t.Fatal(err)
	}
	if _, _, err := service.Login("status@example.test", "status-test-password"); !errors.Is(err, ErrAccountDisabled) {
		t.Fatalf("disabled login error=%v", err)
	}
	if claims, err := service.ValidateToken(token); claims != nil || !errors.Is(err, ErrAccountDisabled) {
		t.Fatalf("disabled JWT claims=%+v err=%v", claims, err)
	}
	handler := service.RequireAuth(func(http.ResponseWriter, *http.Request) { t.Fatal("disabled JWT reached handler") })
	req := httptest.NewRequest(http.MethodGet, "/profile", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	handler(rec, req)
	if rec.Code != http.StatusUnauthorized || !strings.Contains(rec.Body.String(), `"error_code":"account_disabled"`) {
		t.Fatalf("disabled RequireAuth: HTTP %d %s", rec.Code, rec.Body.String())
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionRestore); err != nil {
		t.Fatal(err)
	}
	if claims, err := service.ValidateToken(token); claims != nil || !errors.Is(err, ErrSessionRevoked) {
		t.Fatalf("pre-disable JWT revived: claims=%+v err=%v", claims, err)
	}
	fresh, restored, err := service.Login("status@example.test", "status-test-password")
	if err != nil || fresh == "" || restored.AuthEpoch != 2 {
		t.Fatalf("restored login: token=%t user=%+v err=%v", fresh != "", restored, err)
	}
	if claims, err := service.ValidateToken(fresh); err != nil || claims.UserID != user.ID || claims.AuthEpoch != 2 {
		t.Fatalf("fresh JWT: claims=%+v err=%v", claims, err)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionBan); err != nil {
		t.Fatal(err)
	}
	if _, _, err := service.Login("status@example.test", "status-test-password"); !errors.Is(err, ErrAccountBanned) {
		t.Fatalf("banned login error=%v", err)
	}
	if claims, err := service.ValidateToken(fresh); claims != nil || !errors.Is(err, ErrAccountBanned) {
		t.Fatalf("banned JWT claims=%+v err=%v", claims, err)
	}
}

func TestLegacyTokenWithoutEpochStaysCompatibleUntilAccountTransition(t *testing.T) {
	db, err := database.New(filepath.Join(t.TempDir(), "legacy-jwt.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := NewService("legacy-jwt-test-secret", db)
	_, user, err := service.Register("legacy-jwt@example.test", "legacy-test-password")
	if err != nil {
		t.Fatal(err)
	}
	claims := &Claims{UserID: user.ID, Email: user.Email, RegisteredClaims: jwt.RegisteredClaims{
		Issuer: "p2pnet", IssuedAt: jwt.NewNumericDate(time.Now()), ExpiresAt: jwt.NewNumericDate(time.Now().Add(time.Hour)),
	}}
	legacyToken, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte("legacy-jwt-test-secret"))
	if err != nil {
		t.Fatal(err)
	}
	validated, err := service.ValidateToken(legacyToken)
	if err != nil || validated.UserID != user.ID {
		t.Fatalf("legacy active token rejected after migration: claims=%+v err=%v", validated, err)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionDisable); err != nil {
		t.Fatal(err)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionRestore); err != nil {
		t.Fatal(err)
	}
	if _, err := service.ValidateToken(legacyToken); !errors.Is(err, ErrSessionRevoked) {
		t.Fatalf("legacy token must not revive after transition: %v", err)
	}
}

func TestRequireAnyAuthRejectsDisabledDeviceAndJWT(t *testing.T) {
	db, err := database.New(filepath.Join(t.TempDir(), "dual-status.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := NewService("dual-status-test-secret", db)
	token, user, err := service.Register("dual-status@example.test", "dual-test-password")
	if err != nil {
		t.Fatal(err)
	}
	device, err := db.CreateDevice(user.ID, "default", "dual-pub", "dual-device", "linux", "")
	if err != nil {
		t.Fatal(err)
	}
	_, deviceToken, err := db.CreateDeviceCredential(device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.SetAccountStatus(context.Background(), user.ID, "operator-a", database.AccountActionDisable); err != nil {
		t.Fatal(err)
	}
	handler := RequireAnyAuth(service, db)(func(http.ResponseWriter, *http.Request) { t.Fatal("revoked identity reached handler") })
	for _, credential := range []string{token, deviceToken} {
		req := httptest.NewRequest(http.MethodGet, "/nodes", nil)
		req.Header.Set("Authorization", "Bearer "+credential)
		rec := httptest.NewRecorder()
		handler(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("disabled identity %s: HTTP %d %s", credential[:4], rec.Code, rec.Body.String())
		}
	}
}
