package database

import (
	"database/sql"
	"fmt"
	"net"
	"strings"
)

func nextIP(ip net.IP) net.IP {
	next := make(net.IP, len(ip))
	copy(next, ip)
	for i := len(next) - 1; i >= 0; i-- {
		next[i]++
		if next[i] > 0 {
			break
		}
	}
	return next
}

func networkIP(ipnet *net.IPNet) net.IP {
	base := ipnet.IP.To4()
	if base == nil {
		base = ipnet.IP
	}
	network := make(net.IP, len(base))
	copy(network, base)
	return network
}

func broadcastIP(ipnet *net.IPNet) net.IP {
	base := networkIP(ipnet)
	broadcast := make(net.IP, len(base))
	for i := range broadcast {
		broadcast[i] = base[i] | ^ipnet.Mask[i]
	}
	return broadcast
}

// reserveVirtualIP validates a requested IP or finds the next available IP in a network.
func (db *DB) reserveVirtualIP(tx *sql.Tx, networkID, userID, requestedIP, excludeDeviceID string) (string, error) {
	var cidr string
	err := tx.QueryRow(`SELECT cidr FROM networks WHERE id = ?`, networkID).Scan(&cidr)
	if err != nil {
		return "", fmt.Errorf("query network cidr: %w", err)
	}

	_, ipnet, err := net.ParseCIDR(cidr)
	if err != nil {
		return "", fmt.Errorf("parse network cidr '%s': %w", cidr, err)
	}

	personal := networkID == "default"
	if personal && userID == "" {
		return "", fmt.Errorf("personal address allocation requires an account")
	}
	pool := "network_id = ? AND network_id <> 'default'"
	poolArgs := []any{networkID}
	if personal {
		pool = "network_id = 'default' AND user_id = ?"
		poolArgs = []any{userID}
	}

	network := networkIP(ipnet)
	broadcast := broadcastIP(ipnet)
	requestedIP = strings.TrimSpace(requestedIP)
	if requestedIP != "" {
		ip := net.ParseIP(requestedIP).To4()
		if ip == nil {
			return "", fmt.Errorf("virtual_ip must be an IPv4 address")
		}
		if !ipnet.Contains(ip) {
			return "", fmt.Errorf("virtual_ip %s is outside network CIDR %s", ip.String(), cidr)
		}
		if ip.Equal(network) || ip.Equal(broadcast) {
			return "", fmt.Errorf("virtual_ip %s cannot be the network or broadcast address", ip.String())
		}
		var existingID string
		err := tx.QueryRow(`SELECT id FROM devices WHERE `+pool+` AND virtual_ip = ? LIMIT 1`, append(poolArgs, ip.String())...).Scan(&existingID)
		if err == nil && existingID != excludeDeviceID {
			return "", fmt.Errorf("virtual_ip %s is already assigned", ip.String())
		}
		if err != nil && err != sql.ErrNoRows {
			return "", err
		}
		return ip.String(), nil
	}

	rows, err := tx.Query(`SELECT virtual_ip FROM devices WHERE `+pool, poolArgs...)
	if err != nil {
		return "", fmt.Errorf("query allocated IPs: %w", err)
	}
	defer rows.Close()

	allocated := make(map[string]bool)
	for rows.Next() {
		var vip string
		if err := rows.Scan(&vip); err != nil {
			return "", err
		}
		allocated[vip] = true
	}

	if err := rows.Err(); err != nil {
		return "", fmt.Errorf("read allocated IPs: %w", err)
	}

	curr := nextIP(network)
	if !personal {
		curr = nextIP(curr) // Keep the existing room/custom-network allocation start.
	}
	for ipnet.Contains(curr) {
		if curr.Equal(broadcast) {
			break
		}
		ipStr := curr.String()
		if !allocated[ipStr] {
			return ipStr, nil
		}
		curr = nextIP(curr)
	}

	return "", fmt.Errorf("IP address pool exhausted for network %s", networkID)
}

// Replace the legacy global constraint atomically without rewriting device rows.
func migrateDeviceAddressIndexes(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	for _, stmt := range []string{
		`CREATE UNIQUE INDEX IF NOT EXISTS idx_devices_personal_ip ON devices(user_id, virtual_ip) WHERE network_id = 'default'`,
		`CREATE UNIQUE INDEX IF NOT EXISTS idx_devices_shared_net_ip ON devices(network_id, virtual_ip) WHERE network_id <> 'default'`,
		`DROP INDEX IF EXISTS idx_devices_net_ip`,
	} {
		if _, err := tx.Exec(stmt); err != nil {
			return fmt.Errorf("migrating device address uniqueness: %w", err)
		}
	}
	return tx.Commit()
}
