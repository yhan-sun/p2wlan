package api

import (
	"errors"
	"net/http"

	"github.com/yhan-sun/p2wlan/server/database"
	"golang.org/x/crypto/bcrypt"
)

func (s *Server) applyForRegistration(w http.ResponseWriter, r *http.Request, email, password string) {
	w.Header().Set("Cache-Control", "no-store")
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "registration failed"})
		return
	}
	id, code, err := s.db.QueueRegistration(r.Context(), email, string(hash))
	switch {
	case errors.Is(err, database.ErrRegistrationConflict):
		writeJSON(w, http.StatusConflict, map[string]string{"error": "account or application already exists", "error_code": "registration_exists"})
	case errors.Is(err, database.ErrRegistrationQueueFull):
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "registration queue is full", "error_code": "registration_queue_full"})
	case err != nil:
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "registration failed"})
	default:
		writeJSON(w, http.StatusAccepted, map[string]string{"status": "pending_approval", "application_id": id, "approval_code": code})
	}
}
