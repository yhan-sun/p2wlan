package database

import (
	"errors"
	"fmt"
	"testing"
)

func TestPersonalSubnetPrefixValidation(t *testing.T) {
	for _, prefix := range []string{"0.0.0.0/0", "192.168.2.3/24", "192.168.0.0/15", "10.0.0.0/8", "10.20.1.1/32", "10.21.1.8/32", "10.21.0.0/16", "127.0.0.1/32", "169.254.1.0/24", "100.64.1.0/24", "224.0.0.1/32", "::ffff:192.168.1.1/128", "fc00::/7", " 192.168.1.0/24"} {
		if _, err := validPersonalSubnet(prefix, "10.20.0.0/16"); !errors.Is(err, ErrSubnetInvalid) {
			t.Errorf("accepted %q: %v", prefix, err)
		}
	}
	for _, prefix := range []string{"10.22.0.0/16", "172.16.1.2/32", "192.168.2.0/24"} {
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
	// Exercise two SQLite handles. A single DB only has one connection and
	// would serialize both operations before the transaction acquires its lock.
	var path string
	if err := db.QueryRow("SELECT file FROM pragma_database_list WHERE name='main'").Scan(&path); err != nil {
		t.Fatal(err)
	}
	secondDB, err := New(path)
	if err != nil {
		t.Fatal(err)
	}
	defer secondDB.Close()
	start, results := make(chan struct{}), make(chan error, 2)
	go func() {
		<-start
		prefix := "192.168.42.0/24"
		results <- db.SetPersonalSubnetRoute(t.Context(), a, &prefix)
	}()
	go func() {
		<-start
		prefix := "192.168.42.10/32"
		results <- secondDB.SetPersonalSubnetRoute(t.Context(), b, &prefix)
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

func TestPersonalSubnetOfflineGatewayCannotPublishOrRenew(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-presence")
	a := newSubnetTestDevice(t, db, owner, "gateway")
	consumer := newSubnetTestDevice(t, db, owner, "consumer")
	prefix := "192.168.20.0/24"
	if err := db.SetPersonalSubnetRoute(t.Context(), a, &prefix); err != nil {
		t.Fatal(err)
	}
	for _, update := range []string{
		`UPDATE devices SET online=0 WHERE id=?`,
		`UPDATE devices SET online=1,last_seen=unixepoch()-120 WHERE id=?`,
	} {
		if _, err := db.Exec(update, a.DeviceID); err != nil {
			t.Fatal(err)
		}
		expectSubnetCount(t, db, consumer, 0)
		if err := db.SetPersonalSubnetRoute(t.Context(), a, &prefix); !errors.Is(err, ErrSubnetGatewayOffline) {
			t.Fatalf("offline gateway renewal: %v", err)
		}
		if err := db.SetPersonalSubnetRoute(t.Context(), a, nil); err != nil {
			t.Fatalf("offline withdrawal: %v", err)
		}
		if err := db.SetPersonalSubnetRoute(t.Context(), a, &prefix); !errors.Is(err, ErrSubnetGatewayOffline) {
			t.Fatalf("offline gateway publication: %v", err)
		}
	}
}

func TestPersonalSubnetCatalogCapAndRenewal(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-cap")
	var first SubnetRouteSession
	for i := 0; i < maxAccountSubnets; i++ {
		actor := newSubnetTestDevice(t, db, owner, fmt.Sprintf("gateway-%d", i))
		if i == 0 {
			first = actor
		}
		prefix := fmt.Sprintf("192.168.%d.0/24", i)
		if err := db.SetPersonalSubnetRoute(t.Context(), actor, &prefix); err != nil {
			t.Fatalf("gateway %d: %v", i, err)
		}
	}
	overflow := newSubnetTestDevice(t, db, owner, "overflow")
	extra := "192.168.99.0/24"
	if err := db.SetPersonalSubnetRoute(t.Context(), overflow, &extra); !errors.Is(err, ErrSubnetConflict) {
		t.Fatalf("exceeded catalog capacity: %v", err)
	}
	renew := "192.168.0.0/24"
	if err := db.SetPersonalSubnetRoute(t.Context(), first, &renew); err != nil {
		t.Fatalf("renew at capacity: %v", err)
	}
	expectSubnetCount(t, db, overflow, maxAccountSubnets)
}

func TestPersonalSubnetCatalogDeadlineUsesEarliestExpiry(t *testing.T) {
	db := roomTestDB(t)
	owner := roomTestUser(t, db, "subnet-ttl")
	gateway := newSubnetTestDevice(t, db, owner, "gateway")
	consumer := newSubnetTestDevice(t, db, owner, "consumer")
	prefix := "172.18.1.14/32"
	if err := db.SetPersonalSubnetRoute(t.Context(), gateway, &prefix); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ update, id string }{
		{fmt.Sprintf("UPDATE devices SET last_seen=unixepoch()-5 WHERE id=? RETURNING last_seen+%d", DeviceOnlineTTL), gateway.DeviceID},
		{`UPDATE device_credentials SET expires_at=unixepoch()+8 WHERE device_id=? RETURNING expires_at`, gateway.DeviceID},
		{`UPDATE personal_subnet_routes SET expires_at=unixepoch()+6 WHERE device_id=? RETURNING expires_at`, gateway.DeviceID},
		{`UPDATE device_credentials SET expires_at=unixepoch()+4 WHERE device_id=? RETURNING expires_at`, consumer.DeviceID},
	} {
		var deadline int64
		if err := db.QueryRow(tc.update, tc.id).Scan(&deadline); err != nil {
			t.Fatal(err)
		}
		routes, err := db.ListPersonalSubnetRoutes(t.Context(), consumer)
		if err != nil || len(routes) != 1 || routes[0].ExpiresAt != deadline || routes[0].Remaining <= 0 || routes[0].Remaining > DeviceOnlineTTL {
			t.Fatalf("invalid effective lease deadline: want %d, got %+v, %v", deadline, routes, err)
		}
	}
}
