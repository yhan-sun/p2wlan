package main

import (
	"crypto/ed25519"
	"testing"
	"time"

	"github.com/yhan-sun/p2wlan/server/auth"
)

func TestControlSignedRelayTicketRevokedByCredentialAndJTI(t *testing.T) {
	t.Setenv("RELAY_TICKET_SIGNER_JSON", `{"active":{"kid":"control-key","private_key":"0101010101010101010101010101010101010101010101010101010101010101"}}`)
	signer, err := auth.LoadSignerFromEnv()
	if err != nil {
		t.Fatal(err)
	}
	server := &RelayServer{
		config: &RelayConfig{
			RelayAudience:      "relay-test",
			RelayRegion:        "test-region",
			TicketMaxClockSkew: time.Second,
		},
		ticketKeyring: map[string]ed25519.PublicKey{signer.ActiveKid(): signer.ActivePublicKey()},
	}
	now := time.Now()
	oldTicket, _, oldJTI, err := signer.SignTicketWithID("device-a", "credential-old", "scope", "device-a", "relay-test", "test-region", now)
	if err != nil {
		t.Fatal(err)
	}
	newTicket, _, newJTI, err := signer.SignTicketWithID("device-a", "credential-new", "scope", "device-a", "relay-test", "test-region", now)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := server.verifyTicket(oldTicket); err != nil {
		t.Fatalf("old ticket rejected before revocation: %v", err)
	}
	if _, err := server.verifyTicket(newTicket); err != nil {
		t.Fatalf("new ticket rejected before revocation: %v", err)
	}
	if err := server.applyRevocationSnapshot(relayRevocationFeedSnapshot{
		Version:              1,
		RevokedCredentialIDs: []string{"credential-old"},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := server.verifyTicket(oldTicket); err == nil {
		t.Fatal("control-signed ticket with revoked credential must be rejected")
	}
	if _, err := server.verifyTicket(newTicket); err != nil {
		t.Fatalf("new credential ticket must remain valid during account restore: %v", err)
	}
	if err := server.applyRevocationSnapshot(relayRevocationFeedSnapshot{
		Version:     2,
		RevokedJTIs: []string{oldJTI, newJTI},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := server.verifyTicket(newTicket); err == nil {
		t.Fatal("control-signed ticket with revoked JTI must be rejected")
	}
}
