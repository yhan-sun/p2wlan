package database

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"time"
)

// ---- Authorization types ----

// DeviceChallenge represents a one-time challenge for device identity verification.
type DeviceChallenge struct {
	ID        string `json:"id"`
	DeviceID  string `json:"device_id"`
	Challenge []byte `json:"challenge"`
	ExpiresAt int64  `json:"expires_at"`
	Consumed  bool   `json:"consumed"`
	CreatedAt int64  `json:"created_at"`
}

// DeviceCredential represents a device-specific authentication token.
type DeviceCredential struct {
	ID        string `json:"id"`
	DeviceID  string `json:"device_id"`
	TokenHash []byte `json:"-"`
	ExpiresAt int64  `json:"expires_at"`
	Revoked   bool   `json:"revoked"`
	CreatedAt int64  `json:"created_at"`
}

// RelayRevocationSnapshot is the control-plane snapshot consumed by relays.
type RelayRevocationSnapshot struct {
	GeneratedAt          string   `json:"generated_at"`
	Version              int64    `json:"version"`
	RevokedDeviceIDs     []string `json:"revoked_device_ids"`
	RevokedCredentialIDs []string `json:"revoked_credential_ids"`
	RevokedJTIs          []string `json:"revoked_jtis,omitempty"`
}

const (
	RelayRevocationDeviceID     = "device_id"
	RelayRevocationCredentialID = "credential_id"
	RelayRevocationJTI          = "jti"
)

var ErrChallengeUnavailable = errors.New("challenge unavailable")

// NetworkMembership links a user to a network.
type NetworkMembership struct {
	ID        string `json:"id"`
	UserID    string `json:"user_id"`
	NetworkID string `json:"network_id"`
	Role      string `json:"role"`
	CreatedAt int64  `json:"created_at"`
}

// ---- Challenge operations ----

// CreateChallenge generates a new device challenge.
func (db *DB) CreateChallenge(deviceID string, challenge []byte, expiresAt int64) (*DeviceChallenge, error) {
	id, err := roomRandomID("challenge-", 16)
	if err != nil {
		return nil, fmt.Errorf("generate challenge ID: %w", err)
	}
	now := time.Now().Unix()
	// Challenges are short-lived one-time records.  Prune terminal rows for
	// this device on the write path so repeated enrollment/credential refresh
	// cannot grow `device_challenges` without bound.  Live challenges remain
	// available, including multiple outstanding challenges from a caller that
	// legitimately has concurrent enrollment attempts.
	if _, err := db.Exec(`DELETE FROM device_challenges
		WHERE device_id = ? AND (consumed = 1 OR expires_at < ?)`, deviceID, now); err != nil {
		return nil, fmt.Errorf("prune device challenges: %w", err)
	}
	_, err = db.Exec(`INSERT INTO device_challenges (id, device_id, challenge, expires_at, consumed, created_at)
        VALUES (?, ?, ?, ?, 0, ?)`, id, deviceID, challenge, expiresAt, now)
	if err != nil {
		return nil, err
	}
	return &DeviceChallenge{
		ID: id, DeviceID: deviceID, Challenge: challenge,
		ExpiresAt: expiresAt, Consumed: false, CreatedAt: now,
	}, nil
}

// GetChallenge retrieves a challenge by ID.
func (db *DB) GetChallenge(challengeID string) (*DeviceChallenge, error) {
	var c DeviceChallenge
	var consumed int
	err := db.QueryRow(`SELECT id, device_id, challenge, expires_at, consumed, created_at
        FROM device_challenges WHERE id = ?`, challengeID).
		Scan(&c.ID, &c.DeviceID, &c.Challenge, &c.ExpiresAt, &consumed, &c.CreatedAt)
	if err != nil {
		return nil, err
	}
	c.Consumed = consumed == 1
	return &c, nil
}

// ConsumeChallenge marks a challenge as consumed (one-time use).
func (db *DB) ConsumeChallenge(challengeID string) error {
	_, err := db.Exec(`UPDATE device_challenges SET consumed = 1 WHERE id = ?`, challengeID)
	return err
}

// ClaimChallenge atomically consumes a live challenge belonging to the
// expected device and returns its contents. Exactly one concurrent caller can
// claim a challenge; a mismatched, expired, missing, or consumed challenge is
// reported uniformly as unavailable.
func (db *DB) ClaimChallenge(challengeID, expectedDeviceID string, now int64) (*DeviceChallenge, error) {
	var challenge DeviceChallenge
	var consumed int
	err := db.QueryRow(`UPDATE device_challenges
		SET consumed = 1
		WHERE id = ? AND device_id = ? AND consumed = 0 AND expires_at >= ?
		RETURNING id, device_id, challenge, expires_at, consumed, created_at`,
		challengeID, expectedDeviceID, now,
	).Scan(
		&challenge.ID,
		&challenge.DeviceID,
		&challenge.Challenge,
		&challenge.ExpiresAt,
		&consumed,
		&challenge.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, ErrChallengeUnavailable
	}
	if err != nil {
		return nil, fmt.Errorf("claim challenge: %w", err)
	}
	challenge.Consumed = consumed == 1
	return &challenge, nil
}

// ---- Credential operations ----

var ErrDeviceSigningKeyMismatch = errors.New("device signing key mismatch")

// CreateDeviceCredential creates a new device credential and returns the credential
// record along with the raw token. The token is only returned once; only its hash is stored.
func (db *DB) CreateDeviceCredential(deviceID string, ttlSec int64) (*DeviceCredential, string, error) {
	tx, err := db.Begin()
	if err != nil {
		return nil, "", err
	}
	defer tx.Rollback()
	credential, token, err := createDeviceCredential(tx, deviceID, ttlSec)
	if err != nil {
		return nil, "", err
	}
	if err := tx.Commit(); err != nil {
		return nil, "", err
	}
	return credential, token, nil
}

// CreateDeviceCredentialForSigningKey issues a credential after the caller verifies the
// one-time challenge signature. The binding and issuance are one transaction so two
// competing first enrollments cannot both create credentials with different keys.
func (db *DB) CreateDeviceCredentialForSigningKey(deviceID, userID, signingKey string, ttlSec int64) (*DeviceCredential, string, error) {
	tx, err := db.Begin()
	if err != nil {
		return nil, "", err
	}
	defer tx.Rollback()
	result, err := tx.Exec(`UPDATE devices
		SET ed25519_public_key=COALESCE(NULLIF(ed25519_public_key,''),?)
		WHERE id=? AND user_id=? AND (COALESCE(ed25519_public_key,'')='' OR lower(ed25519_public_key)=?)`,
		signingKey, deviceID, userID, signingKey)
	if err != nil {
		return nil, "", err
	}
	matched, err := result.RowsAffected()
	if err != nil {
		return nil, "", err
	}
	if matched != 1 {
		return nil, "", ErrDeviceSigningKeyMismatch
	}
	credential, token, err := createDeviceCredential(tx, deviceID, ttlSec)
	if err != nil {
		return nil, "", err
	}
	if err = tx.Commit(); err != nil {
		return nil, "", err
	}
	return credential, token, nil
}

func createDeviceCredential(writer interface {
	Exec(string, ...any) (sql.Result, error)
	QueryRow(string, ...any) *sql.Row
}, deviceID string, ttlSec int64) (*DeviceCredential, string, error) {
	// Fence credential enrollment against an account disable/ban transaction:
	// with the single-writer SQLite serialization, either this transaction
	// commits first and SetAccountStatus revokes the new row, or disable wins
	// first and this active-account check rejects enrollment.
	var accountStatus string
	err := writer.QueryRow(`SELECT u.status FROM devices d JOIN users u ON u.id = d.user_id WHERE d.id = ?`, deviceID).
		Scan(&accountStatus)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, "", ErrInvalidDeviceCredential
	}
	if err != nil {
		return nil, "", fmt.Errorf("read credential enrollment account: %w", err)
	}
	if accountStatus != UserStatusActive {
		return nil, "", ErrInvalidDeviceCredential
	}
	rawBytes := make([]byte, 32)
	if _, err := rand.Read(rawBytes); err != nil {
		return nil, "", fmt.Errorf("generate credential token: %w", err)
	}
	rawToken := "dc-" + hex.EncodeToString(rawBytes)
	hash := hashToken(rawToken)
	id, err := roomRandomID("cred-", 16)
	if err != nil {
		return nil, "", fmt.Errorf("generate credential ID: %w", err)
	}
	now := time.Now().Unix()
	expires := now + ttlSec

	_, err = writer.Exec(`INSERT INTO device_credentials (id, device_id, token_hash, expires_at, revoked, created_at)
		VALUES (?, ?, ?, ?, 0, ?)`, id, deviceID, hash, expires, now)
	if err != nil {
		return nil, "", err
	}

	return &DeviceCredential{
		ID: id, DeviceID: deviceID, TokenHash: hash,
		ExpiresAt: expires, Revoked: false, CreatedAt: now,
	}, rawToken, nil
}

// HasActiveDeviceCredential reports whether a device has moved to the modern
// device-auth flow. User-JWT endpoint updates for such a device are management
// metadata changes, not proof that its daemon is currently alive.
func (db *DB) HasActiveDeviceCredential(deviceID string, now int64) (bool, error) {
	var exists int
	err := db.QueryRow(`SELECT EXISTS(
		SELECT 1 FROM device_credentials
		WHERE device_id = ? AND revoked = 0 AND expires_at >= ?
	)`, deviceID, now).Scan(&exists)
	return exists == 1, err
}

// RevokeDeviceCredential revokes a device credential.
func (db *DB) RevokeDeviceCredential(credentialID string) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	now := time.Now().Unix()
	if _, err := tx.Exec(`UPDATE device_credentials SET revoked = 1 WHERE id = ?`, credentialID); err != nil {
		return err
	}
	if _, err := tx.Exec(`INSERT OR IGNORE INTO relay_revocations (kind, value, created_at)
		SELECT ?, id, ? FROM device_credentials WHERE id = ?`,
		RelayRevocationCredentialID, now, credentialID); err != nil {
		return err
	}
	return tx.Commit()
}

// RevokeDeviceCredentials revokes all credentials currently issued to a device.
func (db *DB) RevokeDeviceCredentials(deviceID string) (int64, error) {
	tx, err := db.Begin()
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()

	now := time.Now().Unix()
	if _, err := tx.Exec(`INSERT OR IGNORE INTO relay_revocations (kind, value, created_at)
		SELECT ?, id, ? FROM device_credentials WHERE device_id = ?`,
		RelayRevocationCredentialID, now, deviceID); err != nil {
		return 0, err
	}
	res, err := tx.Exec(`UPDATE device_credentials SET revoked = 1 WHERE device_id = ? AND revoked = 0`, deviceID)
	if err != nil {
		return 0, err
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return 0, err
	}
	if err := tx.Commit(); err != nil {
		return 0, err
	}
	return rows, nil
}

// RecordRelayTicketRevocation stores a ticket jti tombstone for relay denylist feeds.
func (db *DB) RecordRelayTicketRevocation(jti string) error {
	if strings.TrimSpace(jti) == "" {
		return nil
	}
	_, err := db.Exec(`INSERT OR IGNORE INTO relay_revocations (kind, value, created_at) VALUES (?, ?, ?)`,
		RelayRevocationJTI, strings.TrimSpace(jti), time.Now().Unix())
	return err
}

// RelayRevocationSnapshot returns all relay revocation tombstones.
func (db *DB) RelayRevocationSnapshot() (*RelayRevocationSnapshot, error) {
	if err := db.PruneRelayRevocations(time.Now()); err != nil {
		return nil, err
	}
	tx, err := db.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	snapshot := emptyRevocations()
	if err := tx.QueryRow(`SELECT revision FROM relay_revocation_clock WHERE id=1`).Scan(&snapshot.Version); err != nil {
		return nil, err
	}
	rows, err := tx.Query(`SELECT kind,value FROM relay_revocations ORDER BY kind,value`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var kind, value string
		if err := rows.Scan(&kind, &value); err != nil {
			return nil, err
		}
		if err := appendRevocation(&snapshot, kind, value); err != nil {
			return nil, err
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return &snapshot, nil
}

// hashToken returns a SHA-256 hash of an opaque credential token.
func hashToken(token string) []byte {
	h := sha256.Sum256([]byte(token))
	return h[:]
}
