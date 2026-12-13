package auth_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/db"
)

func openTestAuth(t *testing.T) (*db.Store, string) {
	t.Helper()
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	t.Cleanup(func() { _ = store.Close() })
	return store, filepath.Join(dir, "users")
}

func TestSessionSurvivesServiceRestart(t *testing.T) {
	store, usersDir := openTestAuth(t)
	ctx := context.Background()

	svc1 := auth.NewService(store, usersDir)
	tok, user, err := svc1.LoginOrRegister(ctx, "alice", "secret")
	if err != nil {
		t.Fatalf("LoginOrRegister: %v", err)
	}
	if user.Username != "alice" || !user.HasPassword {
		t.Fatalf("unexpected user: %+v", user)
	}

	// Simulate backend restart with a fresh Service and empty in-memory cache.
	svc2 := auth.NewService(store, usersDir)
	req := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
	req.Header.Set("Authorization", "Bearer "+tok)

	got, err := svc2.AuthenticateRequest(req)
	if err != nil {
		t.Fatalf("AuthenticateRequest after restart: %v", err)
	}
	if got != "alice" {
		t.Fatalf("expected alice, got %q", got)
	}
}

func TestLogoutAndInvalidateUserSessions(t *testing.T) {
	store, usersDir := openTestAuth(t)
	ctx := context.Background()

	svc1 := auth.NewService(store, usersDir)
	tok1, _, err := svc1.LoginOrRegister(ctx, "bob", "")
	if err != nil {
		t.Fatalf("login 1: %v", err)
	}
	tok2, _, err := svc1.LoginOrRegister(ctx, "bob", "")
	if err != nil {
		t.Fatalf("login 2: %v", err)
	}

	if err := svc1.Logout(ctx, tok1); err != nil {
		t.Fatalf("Logout: %v", err)
	}

	// Verify tok1 is rejected both in svc1 and after restart in svc2, while tok2 remains valid.
	svc2 := auth.NewService(store, usersDir)
	for _, svc := range []*auth.Service{svc1, svc2} {
		req1 := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
		req1.Header.Set("Authorization", "Bearer "+tok1)
		if _, err := svc.AuthenticateRequest(req1); err == nil {
			t.Fatalf("expected revoked token to fail")
		}

		req2 := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
		req2.Header.Set("Authorization", "Bearer "+tok2)
		if u, err := svc.AuthenticateRequest(req2); err != nil || u != "bob" {
			t.Fatalf("expected second token to remain valid, got %q err=%v", u, err)
		}
	}

	if err := svc2.InvalidateUserSessions(ctx, "bob"); err != nil {
		t.Fatalf("InvalidateUserSessions: %v", err)
	}
	req2 := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
	req2.Header.Set("Authorization", "Bearer "+tok2)
	if _, err := svc2.AuthenticateRequest(req2); err == nil {
		t.Fatalf("expected invalidated user token to fail")
	}
}

func TestPasswordVerification(t *testing.T) {
	store, usersDir := openTestAuth(t)
	ctx := context.Background()
	svc := auth.NewService(store, usersDir)

	if _, _, err := svc.LoginOrRegister(ctx, "carol", "pw1"); err != nil {
		t.Fatalf("register carol: %v", err)
	}
	if _, _, err := svc.LoginOrRegister(ctx, "carol", "wrong"); err == nil {
		t.Fatalf("expected wrong password to fail")
	}
	if _, _, err := svc.LoginOrRegister(ctx, "carol", "pw1"); err != nil {
		t.Fatalf("expected right password to succeed: %v", err)
	}
}
