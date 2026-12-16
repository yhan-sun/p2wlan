package database

import (
	"context"
	"database/sql"
	"errors"
	"net/netip"
)

const (
	subnetLeaseSeconds = 30
	maxAccountSubnets  = 32
)

var (
	ErrSubnetInvalid        = errors.New("subnet must be a canonical RFC1918 IPv4 prefix outside personal and room overlays")
	ErrSubnetGatewayOffline = errors.New("subnet gateway is offline")
	ErrSubnetForbidden      = errors.New("subnet routes require a current personal device session")
	ErrSubnetConflict       = errors.New("subnet overlaps another active route or account limit was reached")
)

var privateSubnetBlocks = [...]netip.Prefix{
	netip.PrefixFrom(netip.AddrFrom4([4]byte{10, 0, 0, 0}), 8),
	netip.PrefixFrom(netip.AddrFrom4([4]byte{172, 16, 0, 0}), 12),
	netip.PrefixFrom(netip.AddrFrom4([4]byte{192, 168, 0, 0}), 16),
}

type SubnetRouteSession struct {
	DeviceID, CredentialID string
	RegistrationSeq        int64
}

type SubnetRouteLease struct {
	Prefix          string `json:"prefix"`
	GatewayDeviceID string `json:"gateway_device_id"`
	RegistrationSeq int64  `json:"registration_seq"`
	ExpiresAt       int64  `json:"expires_at"`
	Remaining       int64  `json:"remaining_seconds"`
}

func migratePersonalSubnetRoutes(db *sql.DB) error {
	_, err := db.Exec(`CREATE TABLE IF NOT EXISTS personal_subnet_routes (
		device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
		credential_id TEXT NOT NULL,
		registration_seq INTEGER NOT NULL,
		prefix TEXT NOT NULL,
		expires_at INTEGER NOT NULL
	)`)
	return err
}

func validPersonalSubnet(raw, overlay string) (netip.Prefix, error) {
	p, err := netip.ParsePrefix(raw)
	if err != nil || !p.Addr().Is4() || p != p.Masked() || raw != p.String() {
		return netip.Prefix{}, ErrSubnetInvalid
	}
	vpn, err := netip.ParsePrefix(overlay)
	if err != nil || !vpn.Addr().Is4() || vpn.Overlaps(p) || roomSubnetPool.Overlaps(p) {
		return netip.Prefix{}, ErrSubnetInvalid
	}
	for _, block := range privateSubnetBlocks {
		if p.Bits() >= block.Bits() && block.Contains(p.Addr()) {
			return p, nil
		}
	}
	return netip.Prefix{}, ErrSubnetInvalid
}

type personalSubnetActor struct {
	account, platform, overlay string
	now, credentialExpiry      int64
	online                     bool
}

func loadPersonalSubnetActor(ctx context.Context, tx *sql.Tx, s SubnetRouteSession) (personalSubnetActor, error) {
	var a personalSubnetActor
	var seq int64
	err := tx.QueryRowContext(ctx, `SELECT d.user_id,d.platform,n.cidr,unixepoch(),d.registration_seq,
		c.expires_at,d.online=1 AND d.last_seen+?>unixepoch()
		FROM devices d JOIN networks n ON n.id=d.network_id
		JOIN device_credentials c ON c.device_id=d.id AND c.id=?
		WHERE d.id=? AND d.network_id='default' AND d.registration_incarnation>0
		AND c.revoked=0 AND c.expires_at>unixepoch()`, DeviceOnlineTTL, s.CredentialID, s.DeviceID).
		Scan(&a.account, &a.platform, &a.overlay, &a.now, &seq, &a.credentialExpiry, &a.online)
	if errors.Is(err, sql.ErrNoRows) {
		return a, ErrSubnetForbidden
	}
	if err != nil {
		return a, err
	}
	if s.RegistrationSeq <= 0 || seq != s.RegistrationSeq {
		return a, &RegistrationSessionConflictError{CurrentSequence: seq}
	}
	return a, nil
}

func activePersonalSubnetRoutes(ctx context.Context, tx *sql.Tx, a personalSubnetActor) ([]SubnetRouteLease, error) {
	rows, err := tx.QueryContext(ctx, `SELECT r.prefix,r.device_id,r.registration_seq,min(r.expires_at,c.expires_at,d.last_seen+?,?)
		FROM personal_subnet_routes r JOIN devices d ON d.id=r.device_id
		JOIN device_credentials c ON c.id=r.credential_id AND c.device_id=d.id
		WHERE d.user_id=? AND d.network_id='default' AND d.registration_seq=r.registration_seq
		AND d.registration_incarnation>0 AND d.online=1 AND d.last_seen>?
		AND c.revoked=0 AND c.expires_at>? AND r.expires_at>?
		ORDER BY r.prefix,r.device_id LIMIT ?`, DeviceOnlineTTL, a.credentialExpiry, a.account, a.now-DeviceOnlineTTL, a.now, a.now, maxAccountSubnets+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	leases := make([]SubnetRouteLease, 0)
	for rows.Next() {
		var route SubnetRouteLease
		if err := rows.Scan(&route.Prefix, &route.GatewayDeviceID, &route.RegistrationSeq, &route.ExpiresAt); err != nil {
			return nil, err
		}
		route.Remaining = route.ExpiresAt - a.now
		if route.Remaining > subnetLeaseSeconds {
			route.Remaining = subnetLeaseSeconds
		}
		leases = append(leases, route)
	}
	return leases, rows.Err()
}

func (db *DB) ListPersonalSubnetRoutes(ctx context.Context, s SubnetRouteSession) ([]SubnetRouteLease, error) {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	a, err := loadPersonalSubnetActor(ctx, tx, s)
	if err != nil {
		return nil, err
	}
	return activePersonalSubnetRoutes(ctx, tx, a)
}

func (db *DB) SetPersonalSubnetRoute(ctx context.Context, s SubnetRouteSession, prefix *string) error {
	// Acquire the SQLite write lock before reading the reservation snapshot,
	// including when multiple DB handles share the same control database.
	tx, err := db.beginRoomWriteContext(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	a, err := loadPersonalSubnetActor(ctx, tx, s)
	if err != nil {
		return err
	}
	if prefix == nil {
		if _, err := tx.ExecContext(ctx, `DELETE FROM personal_subnet_routes WHERE device_id=?`, s.DeviceID); err != nil {
			return err
		}
		return tx.Commit()
	}
	if a.platform != "linux" && a.platform != "openwrt" {
		return ErrSubnetForbidden
	}
	if !a.online {
		return ErrSubnetGatewayOffline
	}
	p, err := validPersonalSubnet(*prefix, a.overlay)
	if err != nil {
		return err
	}
	// Include outstanding leases even when their gateway is temporarily offline.
	// Otherwise reconnecting could silently activate two overlapping prefixes.
	routes, err := reservedPersonalSubnetRoutes(ctx, tx, a, s.DeviceID)
	if err != nil {
		return err
	}
	if len(routes) >= maxAccountSubnets {
		return ErrSubnetConflict
	}
	for _, active := range routes {
		other, err := netip.ParsePrefix(active)
		if err != nil || p.Overlaps(other) {
			return ErrSubnetConflict
		}
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO personal_subnet_routes(device_id,credential_id,registration_seq,prefix,expires_at)
		VALUES(?,?,?,?,?) ON CONFLICT(device_id) DO UPDATE SET credential_id=excluded.credential_id,
		registration_seq=excluded.registration_seq,prefix=excluded.prefix,expires_at=excluded.expires_at`,
		s.DeviceID, s.CredentialID, s.RegistrationSeq, p.String(), a.now+subnetLeaseSeconds)
	if err != nil {
		return err
	}
	return tx.Commit()
}

func reservedPersonalSubnetRoutes(ctx context.Context, tx *sql.Tx, a personalSubnetActor, exclude string) ([]string, error) {
	rows, err := tx.QueryContext(ctx, `SELECT r.prefix FROM personal_subnet_routes r
		JOIN devices d ON d.id=r.device_id JOIN device_credentials c ON c.id=r.credential_id AND c.device_id=d.id
		WHERE d.user_id=? AND d.network_id='default' AND d.registration_seq=r.registration_seq
		AND c.revoked=0 AND c.expires_at>? AND r.expires_at>? AND d.id!=? LIMIT ?`,
		a.account, a.now, a.now, exclude, maxAccountSubnets)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var prefixes []string
	for rows.Next() {
		var prefix string
		if err := rows.Scan(&prefix); err != nil {
			return nil, err
		}
		prefixes = append(prefixes, prefix)
	}
	return prefixes, rows.Err()
}
