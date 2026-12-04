package api

import (
	"fmt"
	"os"
	"strings"
)

func registrationClosedFromEnv() (bool, error) {
	const env = "CONTROL_REGISTRATION_MODE"
	raw, configured := os.LookupEnv(env)
	if !configured {
		return false, nil // Preserve behavior for deployments predating the setting.
	}
	switch strings.TrimSpace(raw) {
	case "open":
		return false, nil
	case "closed":
		return true, nil
	default:
		return false, fmt.Errorf("%s must be open or closed", env)
	}
}
