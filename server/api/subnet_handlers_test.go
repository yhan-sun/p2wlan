package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
)

func TestPersonalSubnetRoutesHTTP(t *testing.T) {
	db, err := database.New(filepath.Join(t.TempDir(), "control.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	service := auth.NewService("subnet-routes-test-secret", db)
	s := NewServer(service, nil, db)
	mux := http.NewServeMux()
	s.RegisterSubnetRoutes(mux)
	mux.HandleFunc("POST /api/v1/devices", auth.RequireAnyAuth(service, db)(s.RegisterDevice))

	request := func(method, path, bearer, seq, body string, want int) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+bearer)
		req.Header.Set(auth.RegistrationSequenceHeader, seq)
		res := httptest.NewRecorder()
		mux.ServeHTTP(res, req)
		if res.Code != want {
			t.Fatalf("%s %s HTTP %d, want %d: %s", method, path, res.Code, want, res.Body.String())
		}
		return res
	}

	registerUser := func(email string) string {
		t.Helper()
		token, _, err := service.Register(email, "account-password")
		if err != nil {
			t.Fatal(err)
		}
		return token
	}

	registerDevice := func(account, key, platform string) (string, string) {
		t.Helper()
		body := `{"network_id":"default","registration_incarnation":10,"device_name":"fixture","public_key":"` + key + `","platform":"` + platform + `"}`
		res := request("POST", "/api/v1/devices", account, "", body, 200)
		var out struct {
			ID  string `json:"node_id"`
			Seq int64  `json:"registration_seq"`
		}
		if err := json.Unmarshal(res.Body.Bytes(), &out); err != nil || out.ID == "" || out.Seq == 0 {
			t.Fatalf("invalid registration: %+v, %v", out, err)
		}
		_, credential, err := db.CreateDeviceCredential(out.ID, 3600)
		if err != nil {
			t.Fatal(err)
		}
		return credential, strconv.FormatInt(out.Seq, 10)
	}

	const path = "/api/v1/subnet-routes"
	const prefix = "192.168.50.0/24"
	const body = `{"prefix":"` + prefix + `"}`
	account := registerUser("subnet-owner@example.com")
	gateway, seq := registerDevice(account, "subnet-gateway", "linux")
	consumer, consumerSeq := registerDevice(account, "subnet-consumer", "windows")
	other, otherSeq := registerDevice(registerUser("subnet-other@example.com"), "subnet-other", "linux")

	request("PUT", path, account, seq, body, 401)
	request("PUT", path, gateway, "", body, 409)
	request("PUT", path, gateway, seq, `{"prefix":null}`, 400)
	request("PUT", path, gateway, seq, body+body, 400)
	request("PUT", path, gateway, seq, `{"prefix":"`+prefix+`","user_id":"other"}`, 400)
	request("PUT", path, consumer, consumerSeq, body, 403)
	request("PUT", path, gateway, seq, body, 204)

	get := func(credential, sequence string, visible bool) {
		t.Helper()
		r := request("GET", path, credential, sequence, "", 200)
		if r.Header().Get("Cache-Control") != "no-store" || strings.Contains(r.Body.String(), prefix) != visible {
			t.Fatalf("invalid route visibility or cache policy: %s", r.Body.String())
		}
	}
	get(consumer, consumerSeq, true)
	get(other, otherSeq, false)
	// Go's ServeMux matches HEAD to GET. A metadata check must never withdraw.
	if res := request("HEAD", path, gateway, seq, "", 200); res.Body.Len() != 0 {
		t.Fatal("HEAD returned a response body")
	}
	get(consumer, consumerSeq, true)
	request("DELETE", path, other, otherSeq, "", 204)
	get(consumer, consumerSeq, true)
	request("DELETE", path, gateway, seq, "", 204)
	get(consumer, consumerSeq, false)
	if _, err := db.Exec("UPDATE devices SET online=0"); err != nil {
		t.Fatal(err)
	}
	res := request("PUT", path, gateway, seq, body, 409)
	if !strings.Contains(res.Body.String(), "subnet_gateway_offline") {
		t.Fatalf("wrong offline error: %s", res.Body.String())
	}
}
