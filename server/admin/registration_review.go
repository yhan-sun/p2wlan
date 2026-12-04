package admin

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"

	"github.com/yhan-sun/p2wlan/server/database"
)

type registrationReviewStore interface {
	PendingRegistrations(context.Context) ([]database.RegistrationApplication, error)
	RegistrationDecisions(context.Context) ([]database.RegistrationDecision, error)
	DecideRegistration(context.Context, string, string, string, bool) error
}

type registrationReviewer struct {
	store     registrationReviewStore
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
	return &registrationReviewer{store: reviews, actor: actor, tokenHash: sha256.Sum256([]byte(token))}, nil
}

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
