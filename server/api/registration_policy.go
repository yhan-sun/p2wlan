package api

import (
	"fmt"
	"os"
	"strings"
)

type registrationMode string

const (
	registrationOpen     registrationMode = "open"
	registrationClosed   registrationMode = "closed"
	registrationApproval registrationMode = "approval"
)

func registrationModeFromEnv() (registrationMode, error) {
	const env = "CONTROL_REGISTRATION_MODE"
	raw, configured := os.LookupEnv(env)
	if !configured {
		return registrationOpen, nil
	}
	mode := registrationMode(strings.TrimSpace(raw))
	switch mode {
	case registrationOpen, registrationClosed, registrationApproval:
		return mode, nil
	default:
		return "", fmt.Errorf("%s must be open, approval or closed", env)
	}
}

func (s *Server) RegistrationApprovalRequired() bool {
	return s.registrationMode == registrationApproval
}
