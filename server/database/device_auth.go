package database

import (
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"
)

// ErrInvalidDeviceCredential means the database authoritatively rejected a
// credential. Other errors mean validation could not complete; callers must
// deny the request without telling the client to discard its credentials.
var ErrInvalidDeviceCredential = errors.New("invalid device credential")

// ValidateDeviceCredential validates a persisted credential and its current
// device/network authorization. Storage failures remain distinguishable from
// an unknown, expired, revoked or deleted credential.
func (db *DB) ValidateDeviceCredential(token string) (*DeviceCredential, *Device, error) {
	var cred DeviceCredential
	var revoked int
	err := db.QueryRow(`SELECT id, device_id, token_hash, expires_at, revoked, created_at
		FROM device_credentials WHERE token_hash = ?`, hashToken(token)).
		Scan(&cred.ID, &cred.DeviceID, &cred.TokenHash, &cred.ExpiresAt, &revoked, &cred.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil, ErrInvalidDeviceCredential
	}
	if err != nil {
		return nil, nil, fmt.Errorf("read device credential: %w", err)
	}
	cred.Revoked = revoked == 1
	if cred.Revoked || time.Now().Unix() > cred.ExpiresAt {
		return nil, nil, ErrInvalidDeviceCredential
	}
	device, err := db.validateDeviceCredentialAuthority(cred.DeviceID)
	if err != nil {
		return nil, nil, err
	}
	return &cred, device, nil
}

// ValidateDeviceCredentialIdentity revalidates an already authenticated
// credential identity before a long-lived WebSocket is published into the Hub.
// It checks the same credential/device/account/room authority as
// ValidateDeviceCredential without requiring the raw bearer token.
func (db *DB) ValidateDeviceCredentialIdentity(deviceID, credentialID string) error {
	deviceID = strings.TrimSpace(deviceID)
	credentialID = strings.TrimSpace(credentialID)
	if deviceID == "" || credentialID == "" {
		return ErrInvalidDeviceCredential
	}
	var revoked int
	var expiresAt int64
	err := db.QueryRow(`SELECT revoked, expires_at FROM device_credentials WHERE id = ? AND device_id = ?`,
		credentialID, deviceID).Scan(&revoked, &expiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrInvalidDeviceCredential
	}
	if err != nil {
		return fmt.Errorf("read device credential identity: %w", err)
	}
	if revoked == 1 || time.Now().Unix() > expiresAt {
		return ErrInvalidDeviceCredential
	}
	_, err = db.validateDeviceCredentialAuthority(deviceID)
	return err
}

func (db *DB) validateDeviceCredentialAuthority(deviceID string) (*Device, error) {
	device, err := db.GetDevice(deviceID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrInvalidDeviceCredential
	}
	if err != nil {
		return nil, fmt.Errorf("read credential device: %w", err)
	}
	var accountStatus string
	if err := db.QueryRow(`SELECT status FROM users WHERE id = ?`, device.UserID).Scan(&accountStatus); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrInvalidDeviceCredential
		}
		return nil, fmt.Errorf("read credential account: %w", err)
	}
	if accountStatus != UserStatusActive {
		return nil, ErrInvalidDeviceCredential
	}
	if strings.HasPrefix(device.NetworkID, "room-") {
		allowed, err := db.UserHasNetworkAccess(device.UserID, device.NetworkID)
		if err != nil {
			return nil, fmt.Errorf("read credential membership: %w", err)
		}
		if !allowed {
			return nil, ErrRoomAccess
		}
	}
	allowed, err := db.RoomDeviceAllowed(device)
	if err != nil {
		return nil, fmt.Errorf("read credential device access: %w", err)
	}
	if !allowed {
		return nil, ErrRoomAccess
	}
	return device, nil
}
