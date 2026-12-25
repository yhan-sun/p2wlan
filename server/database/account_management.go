package database

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

const (
	AccountActionDisable = "disable"
	AccountActionRestore = "restore"
	AccountActionBan     = "ban"

	adminAuditRetentionRows = 10000
)

var (
	ErrAccountNotFound       = errors.New("account not found")
	ErrAccountStatusConflict = errors.New("account status conflict")
	ErrAccountActionInvalid  = errors.New("invalid account status action")
	ErrAccountInactive       = errors.New("account inactive")
)

// AccountStatusChange is the committed result of one administrator transition.
// DeviceIDs is used by the caller to close active control WebSockets after the
// database transaction has committed.
type AccountStatusChange struct {
	AccountID            string
	Status               string
	AuthEpoch            int64
	RevokedDevices       int
	RevokedCredentials   int
	DeviceIDs            []string
	RevokedCredentialIDs []string
}

// AdminAuditEvent is the redacted operation-log record exposed to the admin
// console. It deliberately contains only opaque identifiers and stable action
// names: never emails, passwords, approval codes, tokens, or Relay tickets.
type AdminAuditEvent struct {
	Seq       int64  `json:"seq"`
	Actor     string `json:"actor"`
	Action    string `json:"action"`
	TargetID  string `json:"target_id"`
	Result    string `json:"result"`
	CreatedAt int64  `json:"created_at"`
}

func insertAdminAuditTx(ctx context.Context, tx *sql.Tx, actor, action, targetID, result string, now int64) error {
	if _, err := tx.ExecContext(ctx, `INSERT INTO admin_audit_log(actor,action,target_id,result,created_at)
		VALUES(?,?,?,?,?)`, actor, action, targetID, result, now); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, `DELETE FROM admin_audit_log WHERE seq <= (SELECT max(seq)-? FROM admin_audit_log)`,
		adminAuditRetentionRows)
	return err
}

// SetAccountStatus atomically changes one account's status, increments its
// session epoch, revokes every device credential on disable/ban, publishes
// Relay credential-revocation tombstones, clears device presence, and records
// one redacted audit event. A failed transaction leaves all of those facts
// unchanged. Restore never un-revokes credentials or removes tombstones.
func (db *DB) SetAccountStatus(ctx context.Context, accountID, actor, action string) (*AccountStatusChange, error) {
	accountID = strings.TrimSpace(accountID)
	actor = strings.TrimSpace(actor)
	if accountID == "" || actor == "" {
		return nil, ErrAccountActionInvalid
	}
	if accountID == "system" {
		return nil, ErrAccountStatusConflict
	}
	switch action {
	case AccountActionDisable, AccountActionRestore, AccountActionBan:
	default:
		return nil, ErrAccountActionInvalid
	}

	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()

	var currentStatus string
	var currentEpoch int64
	if err := tx.QueryRowContext(ctx, `SELECT status,auth_epoch FROM users WHERE id=?`, accountID).Scan(&currentStatus, &currentEpoch); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrAccountNotFound
		}
		return nil, err
	}

	var nextStatus string
	switch action {
	case AccountActionDisable:
		if currentStatus != UserStatusActive {
			return nil, ErrAccountStatusConflict
		}
		nextStatus = UserStatusDisabled
	case AccountActionBan:
		if currentStatus == UserStatusBanned {
			return nil, ErrAccountStatusConflict
		}
		nextStatus = UserStatusBanned
	case AccountActionRestore:
		if currentStatus == UserStatusActive {
			return nil, ErrAccountStatusConflict
		}
		nextStatus = UserStatusActive
	}

	res, err := tx.ExecContext(ctx, `UPDATE users SET status=?, auth_epoch=auth_epoch+1 WHERE id=? AND status=? AND auth_epoch=?`,
		nextStatus, accountID, currentStatus, currentEpoch)
	if err != nil {
		return nil, err
	}
	changed, err := res.RowsAffected()
	if err != nil {
		return nil, err
	}
	if changed != 1 {
		return nil, ErrAccountStatusConflict
	}
	change := &AccountStatusChange{AccountID: accountID, Status: nextStatus, AuthEpoch: currentEpoch + 1}
	now := time.Now().Unix()

	if nextStatus != UserStatusActive {
		rows, err := tx.QueryContext(ctx, `SELECT id FROM devices WHERE user_id=? ORDER BY id`, accountID)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var id string
			if err := rows.Scan(&id); err != nil {
				rows.Close()
				return nil, err
			}
			change.DeviceIDs = append(change.DeviceIDs, id)
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return nil, err
		}
		if err := rows.Close(); err != nil {
			return nil, err
		}
		change.RevokedDevices = len(change.DeviceIDs)

		credentialRows, err := tx.QueryContext(ctx, `SELECT id FROM device_credentials
			WHERE device_id IN (SELECT id FROM devices WHERE user_id=?) ORDER BY id`, accountID)
		if err != nil {
			return nil, err
		}
		for credentialRows.Next() {
			var credentialID string
			if err := credentialRows.Scan(&credentialID); err != nil {
				credentialRows.Close()
				return nil, err
			}
			change.RevokedCredentialIDs = append(change.RevokedCredentialIDs, credentialID)
		}
		if err := credentialRows.Err(); err != nil {
			credentialRows.Close()
			return nil, err
		}
		if err := credentialRows.Close(); err != nil {
			return nil, err
		}
		change.RevokedCredentials = len(change.RevokedCredentialIDs)
		if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO relay_revocations(kind,value,created_at)
			SELECT ?, id, ? FROM device_credentials WHERE device_id IN (SELECT id FROM devices WHERE user_id=?)`,
			RelayRevocationCredentialID, now, accountID); err != nil {
			return nil, err
		}
		if _, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO relay_revocations(kind,value,created_at)
			SELECT ?, jti, ? FROM issued_relay_tickets WHERE user_id=?`, RelayRevocationJTI, now, accountID); err != nil {
			return nil, err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE device_credentials SET revoked=1
			WHERE device_id IN (SELECT id FROM devices WHERE user_id=?)`, accountID); err != nil {
			return nil, err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE devices SET online=0, endpoint='', nat_type='', relay_rtt_ms=NULL
			WHERE user_id=?`, accountID); err != nil {
			return nil, err
		}
	}

	if err := insertAdminAuditTx(ctx, tx, actor, "account."+action, accountID, nextStatus, now); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return change, nil
}

// RecordIssuedRelayTicket stores the JTI and ownership of a signed ticket so
// an account disable/ban can tombstone every previously issued Relay ticket
// without revoking the device ID forever (which would block new credentials
// issued after a restore).
func (db *DB) RecordIssuedRelayTicket(ctx context.Context, jti, deviceID, credentialID, userID string, expiresAt int64) error {
	now := time.Now().Unix()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// Fence the ticket record against a concurrent disable/ban or credential
	// revocation. If this transaction commits first, SetAccountStatus observes
	// and tombstones the JTI; if disable commits first, this check rejects the
	// ticket instead of returning a signed credential for a disabled account.
	var status string
	var revoked int
	var credentialExpiresAt int64
	err = tx.QueryRowContext(ctx, `SELECT u.status, dc.revoked, dc.expires_at
		FROM device_credentials dc
		JOIN devices d ON d.id = dc.device_id
		JOIN users u ON u.id = d.user_id
		WHERE dc.id=? AND dc.device_id=? AND d.user_id=?`, credentialID, deviceID, userID).
		Scan(&status, &revoked, &credentialExpiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrInvalidDeviceCredential
	}
	if err != nil {
		return err
	}
	if status != UserStatusActive || revoked != 0 || credentialExpiresAt <= now {
		return ErrInvalidDeviceCredential
	}
	if _, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO issued_relay_tickets(jti,device_id,credential_id,user_id,expires_at,created_at)
		VALUES(?,?,?,?,?,?)`, jti, deviceID, credentialID, userID, expiresAt, now); err != nil {
		return err
	}
	// Tickets expire within 15 minutes; keep a bounded day for the revocation
	// tombstones and periodically discard rows that can no longer be active.
	if _, err := tx.ExecContext(ctx, `DELETE FROM issued_relay_tickets WHERE expires_at < ?`, now-86400); err != nil {
		return err
	}
	return tx.Commit()
}

// AdminAuditEvents returns the newest redacted admin operations first.
func (db *DB) AdminAuditEvents(ctx context.Context, limit int) ([]AdminAuditEvent, error) {
	if limit <= 0 {
		limit = 100
	}
	if limit > 200 {
		limit = 200
	}
	rows, err := db.QueryContext(ctx, `SELECT seq,actor,action,target_id,result,created_at
		FROM admin_audit_log ORDER BY seq DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	events := []AdminAuditEvent{}
	for rows.Next() {
		var event AdminAuditEvent
		if err := rows.Scan(&event.Seq, &event.Actor, &event.Action, &event.TargetID, &event.Result, &event.CreatedAt); err != nil {
			return nil, err
		}
		events = append(events, event)
	}
	return events, rows.Err()
}
