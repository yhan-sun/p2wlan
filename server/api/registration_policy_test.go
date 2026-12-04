package api

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
)

func TestPublicRegistrationPolicyValidatesAtStartup(t *testing.T) {
	const env = "CONTROL_REGISTRATION_MODE"
	t.Setenv(env, "")
	if err := os.Unsetenv(env); err != nil {
		t.Fatal(err)
	}
	s, err := NewServerFromEnv(nil, nil, nil)
	if err != nil || s.registrationMode != registrationOpen {
		t.Fatalf("unset mode must preserve open registration; err=%v", err)
	}
	for _, setting := range []string{"", " ", "clsoed", "approved"} {
		t.Setenv(env, setting)
		if s, err := NewServerFromEnv(nil, nil, nil); s != nil || err == nil || !strings.Contains(err.Error(), env) {
			t.Fatalf("invalid setting %q did not prevent startup: server=%v err=%v", setting, s, err)
		}
	}
}

func TestClosedPublicRegistrationDoesNotCreateAccountOrBlockExistingLogin(t *testing.T) {
	db, err := database.New(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	service := auth.NewService("test-registration-secret", db)
	_, original, err := service.Register("existing@example.test", "password123")
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("CONTROL_REGISTRATION_MODE", "closed")
	server, err := NewServerFromEnv(service, nil, db)
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /api/v1/register", server.Register)
	mux.HandleFunc("POST /api/v1/login", server.Login)
	post := func(path, payload string) (int, map[string]json.RawMessage) {
		w := httptest.NewRecorder()
		mux.ServeHTTP(w, httptest.NewRequest(http.MethodPost, path, bytes.NewBufferString(payload)))
		var body map[string]json.RawMessage
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatalf("%s: decode HTTP %d: %v", path, w.Code, err)
		}
		return w.Code, body
	}
	const payload = `{"email":"new@example.test","password":"password123"}`
	if status, body := post("/api/v1/register", payload); status != http.StatusForbidden || string(body["error_code"]) != `"registration_closed"` || body["token"] != nil {
		t.Fatalf("registration must be denied without a token: HTTP %d, body=%v", status, body)
	}
	if user, err := db.GetUserByEmail("new@example.test"); user != nil || !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("closed registration changed the database: user=%v err=%v", user, err)
	}

	if status, body := post("/api/v1/login", `{"email":"existing@example.test","password":"password123"}`); status != http.StatusOK || len(body["token"]) == 0 || !bytes.Contains(body["user"], []byte(original.ID)) {
		t.Fatalf("existing account can no longer log in: HTTP %d, body=%v", status, body)
	}

	t.Setenv("CONTROL_REGISTRATION_MODE", "open")
	reopened, err := NewServerFromEnv(service, nil, db)
	if err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	reopened.Register(w, httptest.NewRequest(http.MethodPost, "/api/v1/register", bytes.NewBufferString(payload)))
	if w.Code != http.StatusOK {
		t.Fatalf("reopening must allow registration: HTTP %d: %s", w.Code, w.Body.String())
	}
}
