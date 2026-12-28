package database

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"errors"
	"time"
)

const maxPendingRegistrations = 100
const registrationApplicationTTL = 7 * 24 * time.Hour

var (
	ErrRegistrationQueueFull   = errors.New("registration queue full")
	ErrRegistrationConflict    = errors.New("registration already exists")
	ErrRegistrationUnavailable = errors.New("registration application no longer pending")
	ErrRegistrationCode        = errors.New("incorrect registration approval code")
)

type RegistrationApplication struct {
	ID        string `json:"id"`
	Email     string `json:"email"`
	ExpiresAt int64  `json:"expires_at"`
}

type RegistrationDecision struct {
	ID        string `json:"id"`
	Actor     string `json:"actor"`
	Result    string `json:"result"`
	DecidedAt int64  `json:"decided_at"`
}

func (db *DB) QueueRegistration(ctx context.Context, email, passwordHash string) (string, string, error) {
	id, err := roomRandomID("req-", 16)
	if err != nil {
		return "", "", err
	}
	code, err := roomRandomID("", 16)
	if err != nil {
		return "", "", err
	}
	digest := sha256.Sum256([]byte(code))
	now := time.Now()
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return "", "", err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, "DELETE FROM registration_applications WHERE expires_at <= ?", now.Unix()); err != nil {
		return "", "", err
	}
	var exists bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE email=? UNION ALL
		SELECT 1 FROM registration_applications WHERE email=?)`, email, email).Scan(&exists); err != nil {
		return "", "", err
	}
	if exists {
		return "", "", ErrRegistrationConflict
	}
	var count int
	if err := tx.QueryRowContext(ctx, "SELECT count(*) FROM registration_applications").Scan(&count); err != nil {
		return "", "", err
	}
	if count >= maxPendingRegistrations {
		return "", "", ErrRegistrationQueueFull
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO registration_applications(id,email,password_hash,code_hash,expires_at)
		VALUES(?,?,?,?,?)`, id, email, passwordHash, digest[:], now.Add(registrationApplicationTTL).Unix())
	if err != nil {
		return "", "", err
	}
	if err := tx.Commit(); err != nil {
		return "", "", err
	}
	return id, code, nil
}

func (db *DB) PendingRegistrations(ctx context.Context) ([]RegistrationApplication, error) {
	rows, err := db.QueryContext(ctx, `SELECT id,email,expires_at FROM registration_applications
		WHERE expires_at > ? ORDER BY expires_at,id LIMIT ?`, time.Now().Unix(), maxPendingRegistrations)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []RegistrationApplication{}
	for rows.Next() {
		var app RegistrationApplication
		if err := rows.Scan(&app.ID, &app.Email, &app.ExpiresAt); err != nil {
			return nil, err
		}
		out = append(out, app)
	}
	return out, rows.Err()
}

func (db *DB) RegistrationDecisions(ctx context.Context) ([]RegistrationDecision, error) {
	rows, err := db.QueryContext(ctx, `SELECT id,actor,result,decided_at FROM registration_decisions
		ORDER BY seq DESC LIMIT 100`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []RegistrationDecision{}
	for rows.Next() {
		var d RegistrationDecision
		if err := rows.Scan(&d.ID, &d.Actor, &d.Result, &d.DecidedAt); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

func (db *DB) DecideRegistration(ctx context.Context, id, actor, code string, approve bool) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	now := time.Now().Unix()
	var email, hash string
	var codeHash []byte
	err = tx.QueryRowContext(ctx, `SELECT email,password_hash,code_hash FROM registration_applications
		WHERE id=? AND expires_at>?`, id, now).Scan(&email, &hash, &codeHash)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrRegistrationUnavailable
	}
	if err != nil {
		return err
	}
	result := "rejected"
	if approve {
		digest := sha256.Sum256([]byte(code))
		if subtle.ConstantTimeCompare(digest[:], codeHash) != 1 {
			return ErrRegistrationCode
		}
		var existing bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM users WHERE email=?)", email).Scan(&existing); err != nil {
			return err
		}
		if existing {
			return ErrRegistrationConflict
		}
		if _, err := insertUser(ctx, tx, email, hash, now); err != nil {
			return err
		}
		result = "approved"
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM registration_applications WHERE id=?", id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO registration_decisions(id,actor,result,decided_at) VALUES(?,?,?,?)", id, actor, result, now); err != nil {
		return err
	}
	// Bound the audit log without storing applicant emails, codes, or credentials.
	if _, err := tx.ExecContext(ctx, "DELETE FROM registration_decisions WHERE seq <= (SELECT max(seq)-10000 FROM registration_decisions)"); err != nil {
		return err
	}
	if err := insertAdminAuditTx(ctx, tx, actor, "registration."+result, id, result, now); err != nil {
		return err
	}
	return tx.Commit()
}
