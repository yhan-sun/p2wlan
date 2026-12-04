package database

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"
)

func TestRegistrationQueueBoundAndConcurrentDecisions(t *testing.T) {
	db, err := New(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	ctx := context.Background()
	for i := 0; i < maxPendingRegistrations; i++ {
		if _, _, err := db.QueueRegistration(ctx, fmt.Sprintf("app%d@example.test", i), "fixture-hash"); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := db.QueueRegistration(ctx, "full@example.test", "fixture-hash"); !errors.Is(err, ErrRegistrationQueueFull) {
		t.Fatalf("full queue: %v", err)
	}
	if _, err := db.Exec("UPDATE registration_applications SET expires_at=? WHERE email=?", time.Now().Add(-time.Second).Unix(), "app0@example.test"); err != nil {
		t.Fatal(err)
	}
	id, code, err := db.QueueRegistration(ctx, "new@example.test", "fixture-hash")
	if err != nil {
		t.Fatal(err)
	}
	results := make(chan error, 2)
	for i := 0; i < 2; i++ {
		go func() { results <- db.DecideRegistration(ctx, id, "reviewer", code, true) }()
	}
	first, second := <-results, <-results
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, ErrRegistrationUnavailable) {
		t.Fatalf("only one approval can succeed: %v, %v", first, second)
	}
	history, err := db.RegistrationDecisions(ctx)
	if err != nil || len(history) != 1 || history[0].ID != id {
		t.Fatalf("approval should be audited exactly once: %v %v", history, err)
	}
}
