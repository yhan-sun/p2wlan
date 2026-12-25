package api

import (
	"github.com/yhan-sun/p2wlan/server/database"
	"github.com/yhan-sun/p2wlan/server/signaling"
)

// WebSocketRegistrationAuthorizer is the final authority check run under the
// signaling Hub's per-device session fence, after the WebSocket upgrade and
// immediately before Hub registration. It revalidates the persisted credential,
// account status, and device/room authority using local SQLite only.
func (s *Server) WebSocketRegistrationAuthorizer() signaling.RegistrationAuthorizer {
	return func(deviceID, credentialID string) error {
		if s == nil || s.db == nil {
			return database.ErrInvalidDeviceCredential
		}
		return s.db.ValidateDeviceCredentialIdentity(deviceID, credentialID)
	}
}
