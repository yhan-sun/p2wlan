package main

import (
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/yhan-sun/p2wlan/server/admin"
	"github.com/yhan-sun/p2wlan/server/api"
	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
	"github.com/yhan-sun/p2wlan/server/signaling"
)

// TestWebSocketDisableRaceAfterAuthBeforeRegistration deterministically pauses
// a WebSocket request after its device auth/recheck has passed but before the
// upgrade and Hub registration, then commits an admin disable. A revoked
// request must never become a live Hub client after the disable committed.
func TestWebSocketDisableRaceAfterAuthBeforeRegistration(t *testing.T) {
	db, err := database.New(filepath.Join(t.TempDir(), "ws-race.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := auth.NewService("ws-race-test-secret", db)
	control, err := api.NewServerFromEnv(service, nil, db)
	if err != nil {
		t.Fatal(err)
	}
	hub := signaling.NewHub()
	readToken := strings.Repeat("r", 32)
	writeToken := strings.Repeat("w", 32)
	console, err := admin.New(db, admin.Config{
		Token:             readToken,
		RegistrationToken: writeToken,
		RegistrationActor: "operator-a",
		DisconnectSessions: func(deviceIDs, credentialIDs []string) {
			for _, id := range deviceIDs {
				hub.DisconnectRevoked(id, credentialIDs)
			}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	adminMux := http.NewServeMux()
	console.RegisterRoutes(adminMux)

	_, user, err := service.Register("ws-race@example.test", "ws-race-password")
	if err != nil {
		t.Fatal(err)
	}
	device, err := db.CreateDevice(user.ID, "default", "ws-race-pub", "ws-race-device", "linux", "")
	if err != nil {
		t.Fatal(err)
	}
	_, deviceToken, err := db.CreateDeviceCredential(device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}

	guardEntered := make(chan struct{})
	releaseGuard := make(chan struct{})
	productionGuard := control.WebSocketRegistrationSessionGuard()
	guard := func(w http.ResponseWriter, r *http.Request) (func(), bool) {
		unlock, ok := productionGuard(w, r)
		if !ok {
			return nil, false
		}
		close(guardEntered)
		<-releaseGuard
		return unlock, true
	}
	hub.SetRegistrationAuthorizer(control.WebSocketRegistrationAuthorizer())
	wsServer := httptest.NewServer(auth.RequireDeviceAuth(db)(signaling.ServeWS(hub, guard)))
	defer wsServer.Close()
	wsURL := "ws" + strings.TrimPrefix(wsServer.URL, "http")
	header := http.Header{}
	header.Set("Authorization", "Bearer "+deviceToken)
	header.Set("Sec-WebSocket-Protocol", signaling.ProtocolName)

	type dialResult struct {
		conn *websocket.Conn
		resp *http.Response
		err  error
	}
	dialDone := make(chan dialResult, 1)
	go func() {
		conn, resp, err := websocket.DefaultDialer.Dial(wsURL, header)
		dialDone <- dialResult{conn: conn, resp: resp, err: err}
	}()
	select {
	case <-guardEntered:
	case <-time.After(5 * time.Second):
		t.Fatal("WebSocket request did not reach post-auth barrier")
	}
	disableReq := httptest.NewRequest(http.MethodPost, "/admin/api/v1/accounts/"+user.ID+"/status", strings.NewReader(`{"action":"disable"}`))
	disableReq.Header.Set("Authorization", "Bearer "+writeToken)
	disableReq.Header.Set("Content-Type", "application/json")
	disableRec := httptest.NewRecorder()
	adminMux.ServeHTTP(disableRec, disableReq)
	if disableRec.Code != http.StatusOK {
		t.Fatalf("disable during WebSocket auth window failed: HTTP %d %s", disableRec.Code, disableRec.Body.String())
	}
	close(releaseGuard)

	var result dialResult
	select {
	case result = <-dialDone:
	case <-time.After(5 * time.Second):
		t.Fatal("WebSocket dial did not finish after disable")
	}
	defer func() {
		if result.conn != nil {
			_ = result.conn.Close()
		}
		if result.resp != nil && result.resp.Body != nil {
			_ = result.resp.Body.Close()
		}
	}()
	if result.err == nil {
		_ = result.conn.SetReadDeadline(time.Now().Add(600 * time.Millisecond))
		_, payload, readErr := result.conn.ReadMessage()
		if readErr == nil {
			t.Fatalf("disabled account received a live WebSocket frame after registration race: %s", string(payload))
		}
		if netErr, ok := readErr.(net.Error); ok && netErr.Timeout() {
			t.Fatalf("disabled WebSocket stayed live instead of closing: %v", readErr)
		}
	}
	// Even if Dial itself failed during the close, no Hub client may remain.
	if hub.Notify(device.ID) {
		t.Fatalf("disabled WebSocket remained registered in Hub")
	}
}

func TestWebSocketBanRaceAfterAuthBeforeRegistration(t *testing.T) {
	f := newWSRaceFixture(t, func(config *admin.Config, hub *signaling.Hub) {
		config.DisconnectSessions = func(deviceIDs, credentialIDs []string) {
			for _, id := range deviceIDs {
				hub.DisconnectRevoked(id, credentialIDs)
			}
		}
	})
	f.hub.SetRegistrationAuthorizer(f.control.WebSocketRegistrationAuthorizer())
	guardEntered := make(chan struct{})
	releaseGuard := make(chan struct{})
	productionGuard := f.control.WebSocketRegistrationSessionGuard()
	guard := func(w http.ResponseWriter, r *http.Request) (func(), bool) {
		unlock, ok := productionGuard(w, r)
		if !ok {
			return nil, false
		}
		close(guardEntered)
		<-releaseGuard
		return unlock, true
	}
	server := httptest.NewServer(auth.RequireDeviceAuth(f.db)(signaling.ServeWS(f.hub, guard)))
	defer server.Close()
	wsURL := "ws" + strings.TrimPrefix(server.URL, "http")
	dialDone := dialWSAsync(wsURL, f.oldToken)
	select {
	case <-guardEntered:
	case <-time.After(5 * time.Second):
		t.Fatal("ban WebSocket request did not reach post-auth barrier")
	}
	banRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(banRec, f.statusRequest("ban"))
	if banRec.Code != http.StatusOK {
		t.Fatalf("ban during WebSocket auth window failed: HTTP %d %s", banRec.Code, banRec.Body.String())
	}
	close(releaseGuard)
	result := waitWSDial(t, dialDone)
	expectWSRejected(t, result)
	if f.hub.Notify(f.device.ID) {
		t.Fatal("banned WebSocket remained registered in Hub")
	}
}

type wsRaceFixture struct {
	db         *database.DB
	service    *auth.Service
	control    *api.Server
	hub        *signaling.Hub
	adminMux   *http.ServeMux
	user       *database.User
	device     *database.Device
	oldToken   string
	readToken  string
	writeToken string
}

type wsDialResult struct {
	conn *websocket.Conn
	resp *http.Response
	err  error
}

func newWSRaceFixture(t *testing.T, configure func(*admin.Config, *signaling.Hub)) *wsRaceFixture {
	t.Helper()
	db, err := database.New(filepath.Join(t.TempDir(), "ws-race-fixture.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	service := auth.NewService("ws-race-fixture-secret", db)
	control, err := api.NewServerFromEnv(service, nil, db)
	if err != nil {
		t.Fatal(err)
	}
	hub := signaling.NewHub()
	readToken := strings.Repeat("r", 32)
	writeToken := strings.Repeat("w", 32)
	config := admin.Config{Token: readToken, RegistrationToken: writeToken, RegistrationActor: "operator-a"}
	if configure != nil {
		configure(&config, hub)
	}
	console, err := admin.New(db, config)
	if err != nil {
		t.Fatal(err)
	}
	adminMux := http.NewServeMux()
	console.RegisterRoutes(adminMux)
	_, user, err := service.Register("ws-race-fixture@example.test", "ws-race-password")
	if err != nil {
		t.Fatal(err)
	}
	device, err := db.CreateDevice(user.ID, "default", "ws-race-fixture-pub", "ws-race-fixture-device", "linux", "")
	if err != nil {
		t.Fatal(err)
	}
	_, oldToken, err := db.CreateDeviceCredential(device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	return &wsRaceFixture{db: db, service: service, control: control, hub: hub, adminMux: adminMux, user: user, device: device, oldToken: oldToken, readToken: readToken, writeToken: writeToken}
}

func (f *wsRaceFixture) statusRequest(action string) *http.Request {
	req := httptest.NewRequest(http.MethodPost, "/admin/api/v1/accounts/"+f.user.ID+"/status", strings.NewReader(`{"action":"`+action+`"}`))
	req.Header.Set("Authorization", "Bearer "+f.writeToken)
	req.Header.Set("Content-Type", "application/json")
	return req
}

func dialWSAsync(url, token string) chan wsDialResult {
	done := make(chan wsDialResult, 1)
	go func() {
		header := http.Header{}
		header.Set("Authorization", "Bearer "+token)
		header.Set("Sec-WebSocket-Protocol", signaling.ProtocolName)
		conn, resp, err := websocket.DefaultDialer.Dial(url, header)
		done <- wsDialResult{conn: conn, resp: resp, err: err}
	}()
	return done
}

func waitWSDial(t *testing.T, done chan wsDialResult) wsDialResult {
	t.Helper()
	select {
	case result := <-done:
		return result
	case <-time.After(5 * time.Second):
		t.Fatal("WebSocket dial did not complete")
		return wsDialResult{}
	}
}

func expectWSReady(t *testing.T, result wsDialResult) {
	t.Helper()
	if result.err != nil {
		t.Fatalf("WebSocket dial failed: %v", result.err)
	}
	if result.conn == nil {
		t.Fatal("WebSocket dial returned no connection")
	}
	_ = result.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	_, payload, err := result.conn.ReadMessage()
	if err != nil {
		t.Fatalf("WebSocket ready frame missing: %v", err)
	}
	if !strings.Contains(string(payload), `"type":"ready"`) {
		t.Fatalf("unexpected WebSocket first frame: %s", string(payload))
	}
	_ = result.conn.SetReadDeadline(time.Time{})
}

func expectWSRejected(t *testing.T, result wsDialResult) {
	t.Helper()
	if result.resp != nil && result.resp.Body != nil {
		defer result.resp.Body.Close()
	}
	if result.err != nil {
		return
	}
	defer result.conn.Close()
	_ = result.conn.SetReadDeadline(time.Now().Add(600 * time.Millisecond))
	_, payload, err := result.conn.ReadMessage()
	if err == nil {
		t.Fatalf("unauthorized WebSocket remained live and delivered: %s", string(payload))
	}
	if netErr, ok := err.(net.Error); ok && netErr.Timeout() {
		t.Fatalf("unauthorized WebSocket stayed open instead of closing: %v", err)
	}
}

func TestWebSocketPendingOldSessionCannotReplaceRestoredSession(t *testing.T) {
	f := newWSRaceFixture(t, nil)
	f.hub.SetRegistrationAuthorizer(f.control.WebSocketRegistrationAuthorizer())
	productionGuard := f.control.WebSocketRegistrationSessionGuard()
	oldGuardEntered := make(chan struct{})
	releaseOldGuard := make(chan struct{})
	oldGuard := func(w http.ResponseWriter, r *http.Request) (func(), bool) {
		unlock, ok := productionGuard(w, r)
		if !ok {
			return nil, false
		}
		// Unlock registration-session serialization so a newer session can
		// connect while this already-authorized old request is still pending.
		unlock()
		close(oldGuardEntered)
		<-releaseOldGuard
		return func() {}, true
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /old", auth.RequireDeviceAuth(f.db)(signaling.ServeWS(f.hub, oldGuard)))
	mux.HandleFunc("GET /new", auth.RequireDeviceAuth(f.db)(signaling.ServeWS(f.hub, productionGuard)))
	server := httptest.NewServer(mux)
	defer server.Close()
	wsBase := "ws" + strings.TrimPrefix(server.URL, "http")

	oldDone := dialWSAsync(wsBase+"/old", f.oldToken)
	select {
	case <-oldGuardEntered:
	case <-time.After(5 * time.Second):
		t.Fatal("old WebSocket did not reach post-auth barrier")
	}
	disableRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(disableRec, f.statusRequest("disable"))
	if disableRec.Code != http.StatusOK {
		t.Fatalf("disable: HTTP %d %s", disableRec.Code, disableRec.Body.String())
	}
	restoreRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(restoreRec, f.statusRequest("restore"))
	if restoreRec.Code != http.StatusOK {
		t.Fatalf("restore: HTTP %d %s", restoreRec.Code, restoreRec.Body.String())
	}
	_, newToken, err := f.db.CreateDeviceCredential(f.device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	newResult := waitWSDial(t, dialWSAsync(wsBase+"/new", newToken))
	expectWSReady(t, newResult)
	defer newResult.conn.Close()
	close(releaseOldGuard)
	oldResult := waitWSDial(t, oldDone)
	expectWSRejected(t, oldResult)

	// The restored new session must remain the live Hub client and receive
	// wakeups; the old pending request must not replace or close it.
	if !f.hub.Notify(f.device.ID) {
		t.Fatal("restored WebSocket unexpectedly offline after old request rejection")
	}
	_ = newResult.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, payload, err := newResult.conn.ReadMessage(); err != nil {
		t.Fatalf("new session was disconnected by rejected old request: %v", err)
	} else if !strings.Contains(string(payload), `"signals_available"`) {
		t.Fatalf("unexpected wakeup payload on new session: %s", string(payload))
	}
	_ = newResult.conn.SetReadDeadline(time.Time{})
}

func TestStaleDisableCallbackCannotDisconnectRestoredSession(t *testing.T) {
	callbackEntered := make(chan struct{})
	releaseCallback := make(chan struct{})
	f := newWSRaceFixture(t, func(config *admin.Config, hub *signaling.Hub) {
		config.DisconnectSessions = func(deviceIDs, credentialIDs []string) {
			close(callbackEntered)
			<-releaseCallback
			for _, id := range deviceIDs {
				hub.DisconnectRevoked(id, credentialIDs)
			}
		}
	})
	f.hub.SetRegistrationAuthorizer(f.control.WebSocketRegistrationAuthorizer())
	productionGuard := f.control.WebSocketRegistrationSessionGuard()
	server := httptest.NewServer(auth.RequireDeviceAuth(f.db)(signaling.ServeWS(f.hub, productionGuard)))
	defer server.Close()
	wsURL := "ws" + strings.TrimPrefix(server.URL, "http")

	oldResult := waitWSDial(t, dialWSAsync(wsURL, f.oldToken))
	expectWSReady(t, oldResult)
	defer oldResult.conn.Close()

	disableDone := make(chan int, 1)
	go func() {
		rec := httptest.NewRecorder()
		f.adminMux.ServeHTTP(rec, f.statusRequest("disable"))
		disableDone <- rec.Code
	}()
	select {
	case <-callbackEntered:
	case <-time.After(5 * time.Second):
		t.Fatal("disable callback did not start")
	}
	// Restore commits while the prior disable's disconnect callback is still
	// pending; a new credential and session can enroll and register.
	restoreRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(restoreRec, f.statusRequest("restore"))
	if restoreRec.Code != http.StatusOK {
		t.Fatalf("restore while stale callback pending: HTTP %d %s", restoreRec.Code, restoreRec.Body.String())
	}
	_, newToken, err := f.db.CreateDeviceCredential(f.device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	newResult := waitWSDial(t, dialWSAsync(wsURL, newToken))
	expectWSReady(t, newResult)
	defer newResult.conn.Close()
	close(releaseCallback)
	select {
	case code := <-disableDone:
		if code != http.StatusOK {
			t.Fatalf("disable callback handler: HTTP %d", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("disable handler did not finish")
	}

	// The stale disable callback revoked only the old credential and must not
	// disconnect or replace the restored credential's live session.
	if !f.hub.Notify(f.device.ID) {
		t.Fatal("restored session offline after stale disable callback")
	}
	_ = newResult.conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	if _, payload, err := newResult.conn.ReadMessage(); err != nil {
		t.Fatalf("stale disable callback disconnected restored session: %v", err)
	} else if !strings.Contains(string(payload), `"signals_available"`) {
		t.Fatalf("unexpected wakeup payload after stale callback: %s", string(payload))
	}
	_ = newResult.conn.SetReadDeadline(time.Time{})

	// Reconnect after restore with the new credential must still work.
	_ = newResult.conn.Close()
	reconnectResult := waitWSDial(t, dialWSAsync(wsURL, newToken))
	expectWSReady(t, reconnectResult)
	defer reconnectResult.conn.Close()
}

func TestConcurrentReconnectAfterRestoreKeepsHubUsable(t *testing.T) {
	f := newWSRaceFixture(t, nil)
	f.hub.SetRegistrationAuthorizer(f.control.WebSocketRegistrationAuthorizer())
	productionGuard := f.control.WebSocketRegistrationSessionGuard()
	server := httptest.NewServer(auth.RequireDeviceAuth(f.db)(signaling.ServeWS(f.hub, productionGuard)))
	defer server.Close()
	wsURL := "ws" + strings.TrimPrefix(server.URL, "http")

	disableRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(disableRec, f.statusRequest("disable"))
	if disableRec.Code != http.StatusOK {
		t.Fatalf("disable: HTTP %d %s", disableRec.Code, disableRec.Body.String())
	}
	restoreRec := httptest.NewRecorder()
	f.adminMux.ServeHTTP(restoreRec, f.statusRequest("restore"))
	if restoreRec.Code != http.StatusOK {
		t.Fatalf("restore: HTTP %d %s", restoreRec.Code, restoreRec.Body.String())
	}
	_, newToken, err := f.db.CreateDeviceCredential(f.device.ID, 3600)
	if err != nil {
		t.Fatal(err)
	}
	start := make(chan struct{})
	results := make(chan wsDialResult, 4)
	for i := 0; i < 4; i++ {
		go func() {
			<-start
			header := http.Header{}
			header.Set("Authorization", "Bearer "+newToken)
			header.Set("Sec-WebSocket-Protocol", signaling.ProtocolName)
			conn, resp, err := websocket.DefaultDialer.Dial(wsURL, header)
			results <- wsDialResult{conn: conn, resp: resp, err: err}
		}()
	}
	close(start)
	var connections []*websocket.Conn
	for i := 0; i < 4; i++ {
		result := waitWSDial(t, results)
		if result.resp != nil && result.resp.Body != nil {
			_ = result.resp.Body.Close()
		}
		if result.err == nil && result.conn != nil {
			connections = append(connections, result.conn)
		}
	}
	if len(connections) == 0 {
		t.Fatal("no concurrent reconnect succeeded after restore")
	}
	if !f.hub.Notify(f.device.ID) {
		t.Fatal("Hub has no live client after concurrent reconnect")
	}
	delivered := false
	for _, conn := range connections {
		_ = conn.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
		_, payload, readErr := conn.ReadMessage()
		if readErr == nil {
			delivered = true
			_ = payload
			break
		}
	}
	if !delivered {
		t.Fatal("no live connection delivered a frame after concurrent reconnect")
	}
	for _, conn := range connections {
		_ = conn.Close()
	}
	// A fresh reconnect after the concurrent batch must still complete.
	finalResult := waitWSDial(t, dialWSAsync(wsURL, newToken))
	expectWSReady(t, finalResult)
	defer finalResult.conn.Close()
	if !f.hub.Notify(f.device.ID) {
		t.Fatal("Hub unusable after concurrent reconnect cleanup")
	}
}
