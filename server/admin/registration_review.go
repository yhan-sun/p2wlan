package admin

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"

	"github.com/yhan-sun/p2wlan/server/database"
)

type registrationReviewStore interface {
	PendingRegistrations(context.Context) ([]database.RegistrationApplication, error)
	RegistrationDecisions(context.Context) ([]database.RegistrationDecision, error)
	DecideRegistration(context.Context, string, string, string, bool) error
}

type accountAdminStore interface {
	SetAccountStatus(context.Context, string, string, string) (*database.AccountStatusChange, error)
}

type auditLogStore interface {
	AdminAuditEvents(context.Context, int) ([]database.AdminAuditEvent, error)
}

type registrationReviewer struct {
	store     registrationReviewStore
	accounts  accountAdminStore
	tokenHash [sha256.Size]byte
	actor     string
}

func newRegistrationReviewer(store Store, config Config) (*registrationReviewer, error) {
	token := strings.TrimSpace(config.RegistrationToken)
	if token == "" {
		if config.RegistrationRequired {
			return nil, errors.New("approval mode requires CONTROL_REGISTRATION_ADMIN_TOKEN")
		}
		return nil, nil
	}
	if len(token) < minAdminTokenLength || len(token) > 256 || token == strings.TrimSpace(config.Token) || strings.TrimSpace(config.Token) == "" {
		return nil, errors.New("CONTROL_REGISTRATION_ADMIN_TOKEN must be 32–256 characters, distinct from CONTROL_ADMIN_TOKEN, and requires the admin console")
	}
	actor := strings.TrimSpace(config.RegistrationActor)
	if !database.ValidUsername(actor) {
		return nil, errors.New("CONTROL_REGISTRATION_ADMIN_NAME must identify the reviewer in the audit log (1–32 characters)")
	}
	reviews, ok := store.(registrationReviewStore)
	if !ok {
		return nil, errors.New("registration review store is required")
	}
	accounts, _ := store.(accountAdminStore)
	return &registrationReviewer{store: reviews, accounts: accounts, actor: actor, tokenHash: sha256.Sum256([]byte(token))}, nil
}

// requireReviewer guards both registration review and account status writes
// with the independent write credential, never the read-only admin token.
func (review *registrationReviewer) requireReviewer(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		setBrowserSecurityHeaders(w)
		w.Header().Set("Cache-Control", "no-store")
		token, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		digest := sha256.Sum256([]byte(strings.TrimSpace(token)))
		if !ok || subtle.ConstantTimeCompare(digest[:], review.tokenHash[:]) != 1 {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "registration reviewer authentication required"})
			return
		}
		next(w, r)
	}
}

func (review *registrationReviewer) queue(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := adminReadRequestContext(r)
	defer cancel()
	pending, err := review.store.PendingRegistrations(ctx)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": "unable to load applications"})
		return
	}
	decisions, err := review.store.RegistrationDecisions(ctx)
	if err != nil {
		writeJSON(w, 500, map[string]string{"error": "unable to load decisions"})
		return
	}
	writeJSON(w, 200, map[string]any{"pending": pending, "decisions": decisions})
}

func (review *registrationReviewer) decide(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Decision string `json:"decision"`
		Code     string `json:"code"`
	}
	id := r.PathValue("id")
	if len(id) > 64 || json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&req) != nil ||
		(req.Decision != "approve" && req.Decision != "reject") || (req.Decision == "approve" && strings.TrimSpace(req.Code) == "") {
		writeJSON(w, 400, map[string]string{"error": "invalid registration decision"})
		return
	}
	ctx, cancel := adminReadRequestContext(r)
	defer cancel()
	err := review.store.DecideRegistration(ctx, id, review.actor, strings.TrimSpace(req.Code), req.Decision == "approve")
	switch {
	case err == nil:
		writeJSON(w, 200, map[string]bool{"success": true})
	case errors.Is(err, database.ErrRegistrationCode):
		writeJSON(w, 409, map[string]string{"error": err.Error(), "code": "approval_code_mismatch"})
	case errors.Is(err, database.ErrRegistrationUnavailable), errors.Is(err, database.ErrRegistrationConflict):
		writeJSON(w, 409, map[string]string{"error": err.Error()})
	default:
		writeJSON(w, 500, map[string]string{"error": fmt.Sprintf("unable to %s application", req.Decision)})
	}
}

func (s *Server) accountStatus(w http.ResponseWriter, r *http.Request) {
	review := s.registration
	if review == nil || review.accounts == nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "account management unavailable", "error_code": "account_management_unavailable"})
		return
	}
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 128 || strings.ContainsAny(id, "\x00\r\n") {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid account id", "error_code": "account_invalid"})
		return
	}
	var req struct {
		Action string `json:"action"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&req) != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid account action", "error_code": "account_action_invalid"})
		return
	}
	req.Action = strings.TrimSpace(req.Action)
	switch req.Action {
	case database.AccountActionDisable, database.AccountActionRestore, database.AccountActionBan:
	default:
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid account action", "error_code": "account_action_invalid"})
		return
	}
	ctx, cancel := adminReadRequestContext(r)
	defer cancel()
	change, err := review.accounts.SetAccountStatus(ctx, id, review.actor, req.Action)
	switch {
	case err == nil:
	case errors.Is(err, database.ErrAccountActionInvalid):
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid account action", "error_code": "account_action_invalid"})
		return
	case errors.Is(err, database.ErrAccountNotFound):
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "account not found", "error_code": "account_not_found"})
		return
	case errors.Is(err, database.ErrAccountStatusConflict):
		writeJSON(w, http.StatusConflict, map[string]string{"error": "account status conflict", "error_code": "account_status_conflict"})
		return
	default:
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "account status update failed", "error_code": "account_status_failed"})
		return
	}
	if change.Status != database.UserStatusActive {
		switch {
		case s.disconnectSessions != nil:
			s.disconnectSessions(change.DeviceIDs, change.RevokedCredentialIDs)
		case s.disconnectDevices != nil:
			s.disconnectDevices(change.DeviceIDs)
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"success":             true,
		"account_id":          change.AccountID,
		"status":              change.Status,
		"revoked_devices":     change.RevokedDevices,
		"revoked_credentials": change.RevokedCredentials,
	})
}

func (s *Server) audit(w http.ResponseWriter, r *http.Request) {
	store, ok := s.store.(auditLogStore)
	if !ok {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "audit log unavailable", "error_code": "audit_unavailable"})
		return
	}
	limit := 100
	if raw := strings.TrimSpace(r.URL.Query().Get("limit")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil || parsed < 1 || parsed > 200 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid audit limit", "error_code": "audit_limit_invalid"})
			return
		}
		limit = parsed
	}
	ctx, cancel := adminReadRequestContext(r)
	defer cancel()
	events, err := store.AdminAuditEvents(ctx, limit)
	if err != nil {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "audit log unavailable", "error_code": "audit_unavailable"})
		return
	}
	if events == nil {
		events = []database.AdminAuditEvent{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"events": events})
}
