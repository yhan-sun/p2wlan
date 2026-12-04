package admin

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/database"
)

func TestAdminSnapshotCursorAndFilterErrorsHaveDistinctRecovery(t *testing.T) {
	token := strings.Repeat("g", 32)
	mux := http.NewServeMux()
	db, err := database.New(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	s, err := New(db, Config{Token: token})
	if err != nil {
		t.Fatal(err)
	}
	s.RegisterRoutes(mux)

	for _, scenario := range []struct {
		name, resource, query, code string
	}{
		{"accounts cursor", "accounts", "cursor=old", "invalid_cursor"},
		{"devices cursor", "devices", "cursor=old", "invalid_cursor"},
		{"networks cursor", "networks", "cursor=old", "invalid_cursor"},
		{"rooms cursor", "rooms", "cursor=old", "invalid_cursor"},
		{"oversized cursor", "devices", "cursor=" + strings.Repeat("x", 4097), "invalid_cursor"},
		{"oversized filter with cursor", "devices", "cursor=old&q=" + strings.Repeat("x", 257), ""},
		{"unsupported device status", "devices", "status=invalid", ""},
		{"unsupported topology filter", "topology", "view=summary&network_id=fixture", ""},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "/admin/api/v1/"+scenario.resource+"?pagination=cursor&"+scenario.query, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			w := httptest.NewRecorder()
			mux.ServeHTTP(w, req)
			if w.Code != http.StatusBadRequest {
				t.Fatalf("status %d, want 400: %s", w.Code, w.Body.String())
			}
			var body struct {
				Code  string `json:"code"`
				Error string `json:"error"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if body.Code != scenario.code || body.Error == "" {
				t.Fatalf("body = %+v, want code %q and a nonempty error", body, scenario.code)
			}
		})
	}
}
