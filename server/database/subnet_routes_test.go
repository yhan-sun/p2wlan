package database

import (
	"errors"
	"testing"
)

func TestPersonalSubnetPrefixValidation(t *testing.T) {
	for _, prefix := range []string{"0.0.0.0/0", "192.168.2.3/24", "192.168.0.0/15", "10.0.0.0/8", "10.20.1.1/32", "127.0.0.1/32", "169.254.1.0/24", "100.64.1.0/24", "224.0.0.1/32", "::ffff:192.168.1.1/128", "fc00::/7", " 192.168.1.0/24"} {
		if _, err := validPersonalSubnet(prefix, "10.20.0.0/16"); !errors.Is(err, ErrSubnetInvalid) {
			t.Errorf("accepted %q: %v", prefix, err)
		}
	}
	for _, prefix := range []string{"10.21.0.0/16", "172.16.1.2/32", "192.168.2.0/24"} {
		if _, err := validPersonalSubnet(prefix, "10.20.0.0/16"); err != nil {
			t.Errorf("rejected %q: %v", prefix, err)
		}
	}
}

func newSubnetTestDevice(t *testing.T, db *DB, owner, name string) SubnetRouteSession {
	t.Helper()
	s, _ := newWakeDevice(t, db, owner, "default", name, false)
	return SubnetRouteSession(s)
}

func expectSubnetCount(t *testing.T, db *DB, actor SubnetRouteSession, count int) {
	t.Helper()
	routes, err := db.ListPersonalSubnetRoutes(t.Context(), actor)
	if err != nil || len(routes) != count {
		t.Fatalf("routes = %+v, %v; want %d", routes, err, count)
	}
}

func TestPersonalSubnetCatalogIsolationAndConflict(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-one")
	other := roomTestUser(t, db, "subnet-two")
	a := newSubnetTestDevice(t, db, owner, "a")
	b := newSubnetTestDevice(t, db, owner, "b")
	c := newSubnetTestDevice(t, db, other, "c")
	prefix, overlapping := "192.168.50.0/24", "192.168.50.9/32"
	for _, s := range []SubnetRouteSession{a, c} {
		if err := db.SetPersonalSubnetRoute(t.Context(), s, &prefix); err != nil {
			t.Fatal(err)
		}
	}
	for _, actor := range []SubnetRouteSession{b, c} {
		want := a.DeviceID
		if actor == c {
			want = c.DeviceID
		}
		routes, err := db.ListPersonalSubnetRoutes(t.Context(), actor)
		if err != nil || len(routes) != 1 || routes[0].GatewayDeviceID != want {
			t.Fatalf("wrong account's route: %+v, %v", routes, err)
		}
	}
	setWakeTestDeviceOffline(t, db, a.DeviceID)
	expectSubnetCount(t, db, b, 0)
	if err := db.SetPersonalSubnetRoute(t.Context(), b, &overlapping); !errors.Is(err, ErrSubnetConflict) {
		t.Fatalf("offline gateway lost the live lease reservation: %v", err)
	}
	if err := db.SetPersonalSubnetRoute(t.Context(), a, nil); err != nil {
		t.Fatal(err)
	}
	if err := db.SetPersonalSubnetRoute(t.Context(), b, &overlapping); err != nil {
		t.Fatal(err)
	}
	expectSubnetCount(t, db, b, 1)
	expectSubnetCount(t, db, c, 1)
}

func TestPersonalSubnetLeaseExpiresAndCannotSurviveReRegistration(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-session")
	a := newSubnetTestDevice(t, db, owner, "a")
	b := newSubnetTestDevice(t, db, owner, "b")
	prefix := "172.16.10.20/32"
	publish := func() {
		t.Helper()
		if err := db.SetPersonalSubnetRoute(t.Context(), a, &prefix); err != nil {
			t.Fatal(err)
		}
		expectSubnetCount(t, db, b, 1)
	}
	publish()
	if _, err := db.Exec(`UPDATE personal_subnet_routes SET expires_at=unixepoch() WHERE device_id=?`, a.DeviceID); err != nil {
		t.Fatal(err)
	}
	expectSubnetCount(t, db, b, 0)
	publish()
	if _, err := db.Exec(`UPDATE devices SET registration_seq=registration_seq+1 WHERE id=?`, a.DeviceID); err != nil {
		t.Fatal(err)
	}
	expectSubnetCount(t, db, b, 0)
	var stale *RegistrationSessionConflictError
	if err := db.SetPersonalSubnetRoute(t.Context(), a, nil); !errors.As(err, &stale) {
		t.Fatalf("stale withdraw: %v", err)
	}
	a.RegistrationSeq++
	publish()
	if err := db.RevokeDeviceCredential(a.CredentialID); err != nil {
		t.Fatal(err)
	}
	expectSubnetCount(t, db, b, 0)
	if err := db.SetPersonalSubnetRoute(t.Context(), a, &prefix); !errors.Is(err, ErrSubnetForbidden) {
		t.Fatalf("revoked credential renewed a route: %v", err)
	}
}

func TestPersonalSubnetRoutesRejectRoomDevices(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-room")
	room, err := db.CreateRoom(owner, "Subnet fixture", "password")
	if err != nil {
		t.Fatal(err)
	}
	s, _ := newWakeDevice(t, db, owner, room.ID, "room", false)
	actor, prefix := SubnetRouteSession(s), "192.168.1.8/32"
	if err := db.SetPersonalSubnetRoute(t.Context(), actor, &prefix); !errors.Is(err, ErrSubnetForbidden) {
		t.Fatalf("room publication: %v", err)
	}
	if _, err := db.ListPersonalSubnetRoutes(t.Context(), actor); !errors.Is(err, ErrSubnetForbidden) {
		t.Fatalf("room discovery: %v", err)
	}
}

func TestPersonalSubnetConcurrentReservationsDoNotOverlap(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-race")
	a := newSubnetTestDevice(t, db, owner, "race-a")
	b := newSubnetTestDevice(t, db, owner, "race-b")
	start, results := make(chan struct{}), make(chan error, 2)
	go func() {
		<-start
		prefix := "192.168.42.0/24"
		results <- db.SetPersonalSubnetRoute(t.Context(), a, &prefix)
	}()
	go func() {
		<-start
		prefix := "192.168.42.10/32"
		results <- db.SetPersonalSubnetRoute(t.Context(), b, &prefix)
	}()
	close(start)
	first, second := <-results, <-results
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, ErrSubnetConflict) {
		t.Fatalf("wanted one publication and one conflict, got %v, %v", first, second)
	}
	expectSubnetCount(t, db, a, 1)
}
