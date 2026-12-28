package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/admin"
	"github.com/yhan-sun/p2wlan/server/api"
	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
)

// TestAccountManagementLifecycleAndRevocation exercises the public Control and
// admin routes for registration/account status operations. It is deliberately
// black-box at the HTTP boundary so server-side enforcement, credential
// revocation, persistence and audit retention are checked together.
func TestAccountManagementLifecycleAndRevocation(t *testing.T) {
	t.Setenv("RELAY_CATALOG_JSON", `[{"region":"test","audience":"relay-test","endpoint":"tls://relay.example:443"}]`)
	t.Setenv("RELAY_TICKET_SIGNER_JSON", `{"active":{"kid":"test-key","private_key":"0101010101010101010101010101010101010101010101010101010101010101"}}`)
	t.Setenv("RELAY_TICKET_SIGNER_KEY_FILE", "")
	t.Setenv("RELAY_TICKET_SIGNER_KID", "")
	t.Setenv("RELAY_REVOCATION_FEED_TOKEN", "feed-test-token")

	dbPath := filepath.Join(t.TempDir(), "account-management.db")
	db, err := database.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	service := auth.NewService("account-management-test-secret", db)
	control, err := api.NewServerFromEnv(service, nil, db)
	if err != nil {
		t.Fatalf("control server: %v", err)
	}
	readToken := strings.Repeat("r", 32)
	writeToken := strings.Repeat("w", 32)
	var disconnected []string
	console, err := admin.New(db, admin.Config{
		Token:             readToken,
		RegistrationToken: writeToken,
		RegistrationActor: "operator-a",
		DisconnectSessions: func(deviceIDs, _ []string) {
			disconnected = append(disconnected, deviceIDs...)
		},
	})
	if err != nil {
		t.Fatalf("admin server: %v", err)
	}
	mux := http.NewServeMux()
	console.RegisterRoutes(mux)
	mux.HandleFunc("POST /api/v1/login", control.Login)
	mux.HandleFunc("GET /api/v1/profile", service.RequireAuth(control.Profile))
	mux.HandleFunc("GET /api/v1/nodes", auth.RequireAnyAuth(service, db)(control.ListNodes))
	mux.HandleFunc("POST /api/v1/relay/tickets", auth.RequireDeviceAuth(db)(control.CreateRelayTicket))
	mux.HandleFunc("GET /api/v1/relay/revocations", control.RelayRevocations)

	request := func(method, path, token string, body any) *httptest.ResponseRecorder {
		t.Helper()
		var reader *bytes.Reader
		if body == nil {
			reader = bytes.NewReader(nil)
		} else {
			encoded, err := json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
			reader = bytes.NewReader(encoded)
		}
		req := httptest.NewRequest(method, path, reader)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		return rec
	}

	const email = "account-lifecycle@example.test"
	const password = "account-test-password"
	userToken, user, err := service.Register(email, password)
	if err != nil {
		t.Fatal(err)
	}
	devices := make([]*database.Device, 0, 2)
	creds := make([]*database.DeviceCredential, 0, 2)
	tokens := make([]string, 0, 2)
	relayTicketJTIs := make([]string, 0, 2)
	for _, name := range []string{"extension-a", "extension-b"} {
		device, err := db.CreateDevice(user.ID, "default", "public-key-"+name, name, "linux", "")
		if err != nil {
			t.Fatal(err)
		}
		cred, token, err := db.CreateDeviceCredential(device.ID, 3600)
		if err != nil {
			t.Fatal(err)
		}
		devices = append(devices, device)
		creds = append(creds, cred)
		tokens = append(tokens, token)
	}
	// The pre-feature database must reject raw status mutations until the
	// migration and account-management path are implemented.
	var initialStatus string
	if err := db.QueryRow(`SELECT status FROM users WHERE id=?`, user.ID).Scan(&initialStatus); err != nil {
		t.Fatalf("users.status migration missing: %v", err)
	}
	if initialStatus != "active" {
		t.Fatalf("migrated account status = %q, want active", initialStatus)
	}
	if got := request(http.MethodGet, "/api/v1/profile", userToken, nil); got.Code != http.StatusOK {
		t.Fatalf("initial profile: HTTP %d %s", got.Code, got.Body.String())
	}
	for _, token := range tokens {
		if got := request(http.MethodGet, "/api/v1/nodes", token, nil); got.Code != http.StatusOK {
			t.Fatalf("initial device control: HTTP %d %s", got.Code, got.Body.String())
		}
		got := request(http.MethodPost, "/api/v1/relay/tickets", token, map[string]any{"audience": "relay-test"})
		if got.Code != http.StatusOK {
			t.Fatalf("initial relay ticket: HTTP %d %s", got.Code, got.Body.String())
		}
		var receipt struct {
			Ticket string `json:"ticket"`
		}
		if err := json.Unmarshal(got.Body.Bytes(), &receipt); err != nil || receipt.Ticket == "" {
			t.Fatalf("initial relay ticket receipt: %v %s", err, got.Body.String())
		}
		relayTicketJTIs = append(relayTicketJTIs, relayJTI(t, receipt.Ticket))
	}

	accounts := request(http.MethodGet, "/admin/api/v1/accounts", readToken, nil)
	if accounts.Code != http.StatusOK || !strings.Contains(accounts.Body.String(), `"status":"active"`) {
		t.Fatalf("account list status: HTTP %d %s", accounts.Code, accounts.Body.String())
	}
	statusPath := "/admin/api/v1/accounts/" + user.ID + "/status"
	if got := request(http.MethodPost, statusPath, readToken, map[string]any{"action": "disable"}); got.Code != http.StatusUnauthorized {
		t.Fatalf("read-only token must not write account status: HTTP %d %s", got.Code, got.Body.String())
	}
	if got := request(http.MethodPost, statusPath, writeToken, map[string]any{"action": "disable"}); got.Code != http.StatusOK {
		t.Fatalf("disable account: HTTP %d %s", got.Code, got.Body.String())
	}
	var status string
	var epoch int64
	if err := db.QueryRow(`SELECT status,auth_epoch FROM users WHERE id=?`, user.ID).Scan(&status, &epoch); err != nil {
		t.Fatal(err)
	}
	if status != "disabled" || epoch < 1 {
		t.Fatalf("after disable status=%q epoch=%d", status, epoch)
	}
	if len(disconnected) != 2 || !((disconnected[0] == devices[0].ID && disconnected[1] == devices[1].ID) || (disconnected[0] == devices[1].ID && disconnected[1] == devices[0].ID)) {
		t.Fatalf("disable did not disconnect every device socket: %v", disconnected)
	}
	disconnected = nil
	if got := request(http.MethodGet, "/api/v1/profile", userToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("old JWT survived disable: HTTP %d %s", got.Code, got.Body.String())
	}
	for _, token := range tokens {
		if got := request(http.MethodGet, "/api/v1/nodes", token, nil); got.Code != http.StatusUnauthorized {
			t.Fatalf("old device credential survived disable: HTTP %d %s", got.Code, got.Body.String())
		}
	}
	login := request(http.MethodPost, "/api/v1/login", "", map[string]any{"email": email, "password": password})
	if login.Code != http.StatusForbidden || !strings.Contains(login.Body.String(), `"error_code":"account_disabled"`) {
		t.Fatalf("disabled login: HTTP %d %s", login.Code, login.Body.String())
	}
	feed := request(http.MethodGet, "/api/v1/relay/revocations?protocol=2&after=0", "feed-test-token", nil)
	if feed.Code != http.StatusOK {
		t.Fatalf("revocation feed: HTTP %d %s", feed.Code, feed.Body.String())
	}
	for _, cred := range creds {
		if !strings.Contains(feed.Body.String(), cred.ID) {
			t.Fatalf("revocation feed missing disabled credential %s: %s", cred.ID, feed.Body.String())
		}
	}
	for _, jti := range relayTicketJTIs {
		if !strings.Contains(feed.Body.String(), jti) {
			t.Fatalf("revocation feed missing issued relay ticket jti %s: %s", jti, feed.Body.String())
		}
	}
	audit := request(http.MethodGet, "/admin/api/v1/audit", readToken, nil)
	if audit.Code != http.StatusOK || !strings.Contains(audit.Body.String(), `"action":"account.disable"`) || !strings.Contains(audit.Body.String(), user.ID) {
		t.Fatalf("audit after disable: HTTP %d %s", audit.Code, audit.Body.String())
	}
	for _, sensitive := range []string{email, password, tokens[0], tokens[1], creds[0].ID, creds[1].ID, userToken} {
		if strings.Contains(audit.Body.String(), sensitive) {
			t.Fatalf("audit leaked sensitive data %q: %s", sensitive, audit.Body.String())
		}
	}

	if got := request(http.MethodPost, statusPath, writeToken, map[string]any{"action": "restore"}); got.Code != http.StatusOK {
		t.Fatalf("restore account: HTTP %d %s", got.Code, got.Body.String())
	}
	if len(disconnected) != 0 {
		t.Fatalf("restore must not disconnect unrelated sockets: %v", disconnected)
	}
	if got := request(http.MethodGet, "/api/v1/profile", userToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("old JWT revived after restore: HTTP %d %s", got.Code, got.Body.String())
	}
	for _, token := range tokens {
		if got := request(http.MethodGet, "/api/v1/nodes", token, nil); got.Code != http.StatusUnauthorized {
			t.Fatalf("old device credential revived after restore: HTTP %d %s", got.Code, got.Body.String())
		}
	}
	login = request(http.MethodPost, "/api/v1/login", "", map[string]any{"email": email, "password": password})
	if login.Code != http.StatusOK {
		t.Fatalf("restored login: HTTP %d %s", login.Code, login.Body.String())
	}
	var loginBody struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(login.Body.Bytes(), &loginBody); err != nil || loginBody.Token == "" {
		t.Fatalf("restored login token missing: %v %s", err, login.Body.String())
	}
	restoredToken := loginBody.Token
	if got := request(http.MethodGet, "/api/v1/profile", restoredToken, nil); got.Code != http.StatusOK {
		t.Fatalf("new JWT after restore: HTTP %d %s", got.Code, got.Body.String())
	}
	redirectedDeviceCredential, deviceToken, err := db.CreateDeviceCredential(devices[0].ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	if got := request(http.MethodGet, "/api/v1/nodes", deviceToken, nil); got.Code != http.StatusOK {
		t.Fatalf("new device credential after restore: HTTP %d %s", got.Code, got.Body.String())
	}
	ticketResp := request(http.MethodPost, "/api/v1/relay/tickets", deviceToken, map[string]any{"audience": "relay-test"})
	if ticketResp.Code != http.StatusOK {
		t.Fatalf("new relay ticket after restore: HTTP %d %s", ticketResp.Code, ticketResp.Body.String())
	}
	var newTicket struct {
		Ticket string `json:"ticket"`
	}
	if err := json.Unmarshal(ticketResp.Body.Bytes(), &newTicket); err != nil || newTicket.Ticket == "" {
		t.Fatalf("new relay ticket receipt: %v %s", err, ticketResp.Body.String())
	}
	newTicketJTI := relayJTI(t, newTicket.Ticket)
	for _, oldJTI := range relayTicketJTIs {
		if newTicketJTI == oldJTI {
			t.Fatalf("new ticket reused revoked jti %s", oldJTI)
		}
	}

	if got := request(http.MethodPost, statusPath, writeToken, map[string]any{"action": "ban"}); got.Code != http.StatusOK {
		t.Fatalf("ban account: HTTP %d %s", got.Code, got.Body.String())
	}
	if len(disconnected) != 2 {
		t.Fatalf("ban did not disconnect every device socket: %v", disconnected)
	}
	login = request(http.MethodPost, "/api/v1/login", "", map[string]any{"email": email, "password": password})
	if login.Code != http.StatusForbidden || !strings.Contains(login.Body.String(), `"error_code":"account_banned"`) {
		t.Fatalf("banned login: HTTP %d %s", login.Code, login.Body.String())
	}
	if got := request(http.MethodGet, "/api/v1/profile", restoredToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("JWT survived ban: HTTP %d %s", got.Code, got.Body.String())
	}
	if got := request(http.MethodGet, "/api/v1/nodes", deviceToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("device credential survived ban: HTTP %d %s", got.Code, got.Body.String())
	}
	feed = request(http.MethodGet, "/api/v1/relay/revocations?protocol=2&after=0", "feed-test-token", nil)
	if feed.Code != http.StatusOK || !strings.Contains(feed.Body.String(), redirectedDeviceCredential.ID) || !strings.Contains(feed.Body.String(), newTicketJTI) {
		t.Fatalf("revocation feed missing newly enrolled credential/ticket: HTTP %d %s", feed.Code, feed.Body.String())
	}
	if got := request(http.MethodPost, statusPath, writeToken, map[string]any{"action": "restore"}); got.Code != http.StatusOK {
		t.Fatalf("restore banned account: HTTP %d %s", got.Code, got.Body.String())
	}
	login = request(http.MethodPost, "/api/v1/login", "", map[string]any{"email": email, "password": password})
	if login.Code != http.StatusOK {
		t.Fatalf("restored banned account login: HTTP %d %s", login.Code, login.Body.String())
	}
	if err := json.Unmarshal(login.Body.Bytes(), &loginBody); err != nil || loginBody.Token == "" {
		t.Fatalf("final login token missing: %v %s", err, login.Body.String())
	}
	finalToken := loginBody.Token
	if got := request(http.MethodGet, "/api/v1/profile", restoredToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("pre-ban JWT revived after ban restore: HTTP %d %s", got.Code, got.Body.String())
	}
	if got := request(http.MethodGet, "/api/v1/nodes", deviceToken, nil); got.Code != http.StatusUnauthorized {
		t.Fatalf("new device credential revived after ban restore: HTTP %d %s", got.Code, got.Body.String())
	}

	// Restart: persistence must preserve status/epoch/revocations/audit and
	// continue rejecting every pre-restart JWT and device credential.
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	restartedDB, err := database.New(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer restartedDB.Close()
	restartedService := auth.NewService("account-management-test-secret", restartedDB)
	restartedControl, err := api.NewServerFromEnv(restartedService, nil, restartedDB)
	if err != nil {
		t.Fatal(err)
	}
	restartedConsole, err := admin.New(restartedDB, admin.Config{Token: readToken, RegistrationToken: writeToken, RegistrationActor: "operator-a"})
	if err != nil {
		t.Fatal(err)
	}
	restartedMux := http.NewServeMux()
	restartedConsole.RegisterRoutes(restartedMux)
	restartedMux.HandleFunc("POST /api/v1/login", restartedControl.Login)
	restartedMux.HandleFunc("GET /api/v1/profile", restartedService.RequireAuth(restartedControl.Profile))
	restartedMux.HandleFunc("GET /api/v1/nodes", auth.RequireAnyAuth(restartedService, restartedDB)(restartedControl.ListNodes))
	restartedMux.HandleFunc("POST /api/v1/relay/tickets", auth.RequireDeviceAuth(restartedDB)(restartedControl.CreateRelayTicket))
	restartedMux.HandleFunc("GET /api/v1/relay/revocations", restartedControl.RelayRevocations)
	restartRequest := func(method, path, token string, body any) *httptest.ResponseRecorder {
		var reader *bytes.Reader
		if body == nil {
			reader = bytes.NewReader(nil)
		} else {
			encoded, _ := json.Marshal(body)
			reader = bytes.NewReader(encoded)
		}
		req := httptest.NewRequest(method, path, reader)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		rec := httptest.NewRecorder()
		restartedMux.ServeHTTP(rec, req)
		return rec
	}
	for _, token := range []string{userToken, restoredToken} {
		if got := restartRequest(http.MethodGet, "/api/v1/profile", token, nil); got.Code != http.StatusUnauthorized {
			t.Fatalf("old JWT revived after restart: HTTP %d %s", got.Code, got.Body.String())
		}
	}
	if got := restartRequest(http.MethodGet, "/api/v1/profile", finalToken, nil); got.Code != http.StatusOK {
		t.Fatalf("current JWT rejected after restart: HTTP %d %s", got.Code, got.Body.String())
	}
	for _, token := range append(append([]string{}, tokens...), deviceToken) {
		if got := restartRequest(http.MethodGet, "/api/v1/nodes", token, nil); got.Code != http.StatusUnauthorized {
			t.Fatalf("device credential revived after restart: HTTP %d %s", got.Code, got.Body.String())
		}
	}
	if got := restartRequest(http.MethodPost, "/api/v1/login", "", map[string]any{"email": email, "password": password}); got.Code != http.StatusOK {
		t.Fatalf("post-restart login: HTTP %d %s", got.Code, got.Body.String())
	}
	restartAudit := restartRequest(http.MethodGet, "/admin/api/v1/audit", readToken, nil)
	if restartAudit.Code != http.StatusOK || !strings.Contains(restartAudit.Body.String(), `"action":"account.ban"`) || !strings.Contains(restartAudit.Body.String(), `"action":"account.restore"`) {
		t.Fatalf("audit after restart: HTTP %d %s", restartAudit.Code, restartAudit.Body.String())
	}
	if strings.Contains(restartAudit.Body.String(), email) || strings.Contains(restartAudit.Body.String(), password) {
		t.Fatalf("audit after restart leaked sensitive data: %s", restartAudit.Body.String())
	}
}

func relayJTI(t *testing.T, ticket string) string {
	t.Helper()
	parts := strings.Split(ticket, ".")
	if len(parts) != 3 {
		t.Fatalf("relay ticket is not a JWT: %q", ticket)
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		t.Fatalf("decode relay ticket payload: %v", err)
	}
	var claims struct {
		ID string `json:"jti"`
	}
	if err := json.Unmarshal(payload, &claims); err != nil || claims.ID == "" {
		t.Fatalf("relay ticket missing jti: %v %s", err, string(payload))
	}
	return claims.ID
}
