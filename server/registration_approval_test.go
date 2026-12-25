package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/admin"
	"github.com/yhan-sun/p2wlan/server/api"
	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
)

func TestRegistrationApprovalAcrossPublicAndAdminRoutes(t *testing.T) {
	t.Setenv("CONTROL_REGISTRATION_MODE", "approval")
	db, err := database.New(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := auth.NewService("test-signing-key", db)
	control, err := api.NewServerFromEnv(service, nil, db)
	if err != nil || !control.RegistrationApprovalRequired() {
		t.Fatalf("approval configuration: %v", err)
	}
	reader := strings.Repeat("r", 32)
	writer := strings.Repeat("w", 32)
	if _, err := admin.New(db, admin.Config{Token: reader, RegistrationRequired: true}); err == nil {
		t.Fatal("started without reviewer")
	}
	if _, err := admin.New(db, admin.Config{Token: reader, RegistrationToken: reader, RegistrationActor: "reviewer-a"}); err == nil {
		t.Fatal("read-only token reused as reviewer")
	}
	console, err := admin.New(db, admin.Config{Token: reader, RegistrationToken: writer, RegistrationActor: "reviewer-a", RegistrationRequired: true})
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	console.RegisterRoutes(mux)
	mux.HandleFunc("POST /api/v1/register", control.Register)
	mux.HandleFunc("POST /api/v1/login", control.Login)
	req := func(method, path, token string, data any, expected int) *httptest.ResponseRecorder {
		t.Helper()
		payload, err := json.Marshal(data)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		r := httptest.NewRequest(method, path, bytes.NewReader(payload))
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		mux.ServeHTTP(w, r)
		if w.Code != expected {
			t.Fatalf("%s %s: got %d want %d", method, path, w.Code, expected)
		}
		return w
	}
	const root = "/admin/api/v1/registration-applications"
	const email = "applicant@example.test"
	const password = "a-test-only-password"
	credentials := map[string]string{"email": email, "password": password}
	resp := req("POST", "/api/v1/register", "", credentials, 202)
	var receipt map[string]string
	if err := json.Unmarshal(resp.Body.Bytes(), &receipt); err != nil {
		t.Fatal(err)
	}
	id, code := receipt["application_id"], receipt["approval_code"]
	if receipt["status"] != "pending_approval" || receipt["token"] != "" || id == "" || code == "" || resp.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("invalid application receipt")
	}
	req("POST", "/api/v1/register", "", credentials, 409)
	req("POST", "/api/v1/login", "", credentials, 401)
	if _, err := db.GetUserByEmail(email); !errors.Is(err, sql.ErrNoRows) {
		t.Fatal("premature account creation")
	}
	req("GET", root, "", nil, 401)
	req("GET", root, reader, nil, 401)
	req("GET", "/admin/api/v1/registration-options", reader, nil, 200)
	queue := req("GET", root, writer, nil, 200).Body.String()
	if !strings.Contains(queue, id) || strings.Contains(queue, code) || strings.Contains(queue, password) || strings.Contains(queue, "password_hash") {
		t.Fatal("unexpected reviewer response")
	}
	approve := map[string]string{"decision": "approve", "code": code}
	req("POST", root+"/"+id, reader, approve, 401)
	req("POST", root+"/"+id, writer, map[string]string{"decision": "approve", "code": "incorrect"}, 409)
	req("POST", "/api/v1/login", "", credentials, 401)
	req("POST", root+"/"+id, writer, approve, 200)
	req("POST", root+"/"+id, writer, approve, 409)
	req("POST", "/api/v1/login", "", credentials, 200)
	var members int
	if err := db.QueryRow(`SELECT count(*) FROM network_memberships WHERE user_id=(SELECT id FROM users WHERE email=?) AND network_id='default'`, email).Scan(&members); err != nil || members != 1 {
		t.Fatalf("approved account membership=%d err=%v", members, err)
	}
	denied := map[string]string{"email": "denied@example.test", "password": password}
	resp = req("POST", "/api/v1/register", "", denied, 202)
	var deniedReceipt map[string]string
	if err := json.Unmarshal(resp.Body.Bytes(), &deniedReceipt); err != nil {
		t.Fatal(err)
	}
	req("POST", root+"/"+deniedReceipt["application_id"], writer, map[string]string{"decision": "reject"}, 200)
	req("POST", "/api/v1/login", "", denied, 401)
	queue = req("GET", root, writer, nil, 200).Body.String()
	for _, expected := range []string{`"pending":[]`, `"approved"`, `"rejected"`, `"reviewer-a"`} {
		if !strings.Contains(queue, expected) {
			t.Fatal("missing audit record:", expected)
		}
	}
	audit := req("GET", "/admin/api/v1/audit", reader, nil, 200).Body.String()
	for _, expected := range []string{`"action":"registration.approved"`, `"action":"registration.rejected"`, `"actor":"reviewer-a"`} {
		if !strings.Contains(audit, expected) {
			t.Fatal("missing unified audit record:", expected)
		}
	}
	for _, sensitive := range []string{email, password, code, deniedReceipt["approval_code"]} {
		if strings.Contains(audit, sensitive) {
			t.Fatal("unified audit leaked sensitive data:", sensitive)
		}
	}
}
