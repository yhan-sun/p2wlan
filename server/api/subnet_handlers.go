package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"

	"github.com/yhan-sun/p2wlan/server/auth"
	"github.com/yhan-sun/p2wlan/server/database"
)

// RegisterSubnetRoutes exposes a device-authenticated catalog only. Serving a
// route lease does not itself enable forwarding on any host.
func (s *Server) RegisterSubnetRoutes(mux *http.ServeMux) {
	for _, method := range []string{http.MethodGet, http.MethodPut, http.MethodDelete} {
		mux.HandleFunc(method+" /api/v1/subnet-routes",
			auth.RequireDeviceAuth(s.db)(s.RequireCurrentDeviceRegistrationSession(s.personalSubnetRoutes)))
	}
}

func (s *Server) personalSubnetRoutes(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	claims, err := auth.GetDeviceClaims(r.Context())
	if err != nil {
		subnetRouteError(w, database.ErrSubnetForbidden)
		return
	}
	seq, _ := currentRequestRegistrationSequence(r)
	session := database.SubnetRouteSession{
		DeviceID: claims.DeviceID, CredentialID: claims.CredentialID, RegistrationSeq: seq,
	}
	var prefix *string
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		routes, err := s.db.ListPersonalSubnetRoutes(r.Context(), session)
		if err != nil {
			subnetRouteError(w, err)
			return
		}
		if r.Method == http.MethodHead {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusOK)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"routes": routes})
		return
	case http.MethodPut:
		var input struct {
			Prefix *string `json:"prefix"`
		}
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512))
		decoder.DisallowUnknownFields()
		if err := decoder.Decode(&input); err != nil || input.Prefix == nil || decoder.Decode(&struct{}{}) != io.EOF {
			subnetRouteError(w, database.ErrSubnetInvalid)
			return
		}
		prefix = input.Prefix
	case http.MethodDelete:
		// Only an explicit DELETE withdraws this gateway's lease.
	default:
		w.Header().Set("Allow", "GET, HEAD, PUT, DELETE")
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if err := s.db.SetPersonalSubnetRoute(r.Context(), session, prefix); err != nil {
		subnetRouteError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func subnetRouteError(w http.ResponseWriter, err error) {
	if writeRegistrationSessionConflict(w, err) {
		return
	}
	status, code := http.StatusInternalServerError, "subnet_internal"
	switch {
	case errors.Is(err, database.ErrSubnetInvalid):
		status, code = http.StatusBadRequest, "subnet_invalid_prefix"
	case errors.Is(err, database.ErrSubnetForbidden):
		status, code = http.StatusForbidden, "subnet_forbidden"
	case errors.Is(err, database.ErrSubnetGatewayOffline):
		status, code = http.StatusConflict, "subnet_gateway_offline"
	case errors.Is(err, database.ErrSubnetConflict):
		status, code = http.StatusConflict, "subnet_overlap_or_limit"
	}
	writeJSON(w, status, map[string]string{"error": "subnet route request rejected", "error_code": code})
}
