package admin

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/yhan-sun/p2wlan/server/database"
)

type connectionTrendsFilterStore struct {
	fakeStore
	filter database.AdminConnectionTrendsFilter
}

func (s *connectionTrendsFilterStore) AdminConnectionTrends(filter database.AdminConnectionTrendsFilter) (*database.AdminConnectionTrends, error) {
	s.filter = filter
	if filter.WindowHours != 0 && (filter.WindowHours < 1 || filter.WindowHours > database.MaxConnectionTrendsWindowHours) {
		return nil, database.ErrInvalidConnectionTrendsWindow
	}
	return s.fakeStore.AdminConnectionTrends(filter)
}

func TestAdminConnectionTrendsPassesNetworkAndWindow(t *testing.T) {
	token := strings.Repeat("t", 32)
	store := &connectionTrendsFilterStore{}
	server, err := New(store, Config{Token: token})
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	req := httptest.NewRequest(
		http.MethodGet,
		"/admin/api/v1/connection-trends?network_id=n1&window_hours=168",
		nil,
	)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if store.filter.NetworkID != "n1" || store.filter.WindowHours != 168 {
		t.Fatalf("unexpected trends filter: %+v", store.filter)
	}
	for _, expected := range []string{
		`"schema_version":1`,
		`"bucket_seconds":3600`,
		`"window_hours":168`,
		`"retention_hours":720`,
		`"network_id":"n1"`,
		`"sample_semantics":"accepted_non_resync_committed_observation_samples"`,
		`"percentile_semantics":"fixed_histogram_upper_bound"`,
	} {
		if !strings.Contains(rec.Body.String(), expected) {
			t.Fatalf("response missing %s: %s", expected, rec.Body.String())
		}
	}
}

func TestAdminConnectionTrendsDefaultsWindow(t *testing.T) {
	token := strings.Repeat("u", 32)
	store := &connectionTrendsFilterStore{}
	server, err := New(store, Config{Token: token})
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	req := httptest.NewRequest(http.MethodGet, "/admin/api/v1/connection-trends", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	if store.filter.WindowHours != 0 {
		t.Fatalf("handler should leave missing window at zero for store normalization, got %+v", store.filter)
	}
	if !strings.Contains(rec.Body.String(), `"window_hours":24`) {
		t.Fatalf("expected default 24h response: %s", rec.Body.String())
	}
}

func TestAdminConnectionTrendsRejectsInvalidWindow(t *testing.T) {
	token := strings.Repeat("v", 32)
	store := &connectionTrendsFilterStore{}
	server, err := New(store, Config{Token: token})
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	for _, path := range []string{
		"/admin/api/v1/connection-trends?window_hours=nope",
		"/admin/api/v1/connection-trends?window_hours=-1",
		"/admin/api/v1/connection-trends?window_hours=721",
	} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("%s: expected 400, got %d: %s", path, rec.Code, rec.Body.String())
		}
	}
}

func TestAdminConnectionTrendsDistinguishesDeletedNetworkFromEmptyNetwork(t *testing.T) {
	db, err := database.New(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	user, err := db.CreateUser("trend-owner@example.test", "fixture-hash")
	if err != nil {
		t.Fatal(err)
	}
	network, err := db.CreateNetwork(user.ID, "Test network", "10.91.0.0/24")
	if err != nil {
		t.Fatal(err)
	}
	token := strings.Repeat("local-fixture-", 3)
	server, err := New(db, Config{Token: token})
	if err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	server.RegisterRoutes(mux)

	request := func(networkID string) *httptest.ResponseRecorder {
		params := url.Values{"window_hours": {"2"}}
		if networkID != "" {
			params.Set("network_id", networkID)
		}
		req := httptest.NewRequest(http.MethodGet, "/admin/api/v1/connection-trends?"+params.Encode(), nil)
		req.Header.Set("Authorization", "Bearer "+token)
		res := httptest.NewRecorder()
		mux.ServeHTTP(res, req)
		return res
	}

	res := request(network.ID)
	var empty database.AdminConnectionTrends
	if err := json.Unmarshal(res.Body.Bytes(), &empty); err != nil {
		t.Fatal(err)
	}
	if res.Code != http.StatusOK || empty.NetworkName != network.Name || len(empty.Buckets) != 2 || empty.Buckets[0].AcceptedObservationSamples != 0 {
		t.Fatalf("known network with no observations should return a scoped empty series: %d %s", res.Code, res.Body)
	}
	if _, err := db.Exec("DELETE FROM networks WHERE id = ?", network.ID); err != nil {
		t.Fatal(err)
	}

	if res := request(network.ID); res.Code != http.StatusNotFound || !strings.Contains(res.Body.String(), `"error":"network not found"`) {
		t.Fatalf("a saved filter for a deleted network should return 404, not a zero-filled timeline: %d %s", res.Code, res.Body)
	}
	if res := request(""); res.Code != http.StatusOK {
		t.Fatalf("global trends must stay available after deletion: %d %s", res.Code, res.Body)
	}
}
