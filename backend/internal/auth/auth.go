package auth

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"

	"github.com/dropdeck/backend/internal/db"
	"golang.org/x/crypto/bcrypt"
)

var (
	ErrInvalidUsername    = errors.New("invalid username: use 1-32 alphanumeric, '_', or '-' characters")
	ErrInvalidCredentials = errors.New("invalid username or password")
	usernamePattern       = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,32}$`)
)

type ctxKey string

const userCtxKey ctxKey = "auth_user"

// Service handles user creation, password verification, and session/Basic Auth.
type Service struct {
	store    *db.Store
	usersDir string

	mu     sync.RWMutex
	tokens map[string]string // token -> username
}

func NewService(store *db.Store, usersDir string) *Service {
	return &Service{
		store:    store,
		usersDir: usersDir,
		tokens:   make(map[string]string),
	}
}

// LoginOrRegister authenticates an existing user or creates a new user account.
// If an account has no password set, passwordless login is permitted.
func (s *Service) LoginOrRegister(ctx context.Context, username, password string) (token string, user db.User, err error) {
	username = strings.TrimSpace(username)
	if !usernamePattern.MatchString(username) {
		return "", db.User{}, ErrInvalidUsername
	}

	u, err := s.store.GetUser(ctx, username)
	if errors.Is(err, db.ErrNotFound) {
		var hash string
		if password != "" {
			hashed, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
			if err != nil {
				return "", db.User{}, err
			}
			hash = string(hashed)
		}
		u, err = s.store.CreateUser(ctx, username, hash)
		if err != nil {
			return "", db.User{}, err
		}
		if err := s.ensureUserDirs(username); err != nil {
			return "", db.User{}, err
		}
	} else if err != nil {
		return "", db.User{}, err
	} else {
		if u.HasPassword {
			if err := bcrypt.CompareHashAndPassword([]byte(u.PasswordHash), []byte(password)); err != nil {
				return "", db.User{}, ErrInvalidCredentials
			}
		}
		if err := s.ensureUserDirs(username); err != nil {
			return "", db.User{}, err
		}
	}

	tok, err := generateToken()
	if err != nil {
		return "", db.User{}, err
	}
	if err := s.store.CreateSession(ctx, tok, u.Username); err != nil {
		return "", db.User{}, err
	}
	s.mu.Lock()
	s.tokens[tok] = u.Username
	s.mu.Unlock()

	return tok, u, nil
}

// SetPassword sets or clears (when empty) the user's password.
func (s *Service) SetPassword(ctx context.Context, username, newPassword string) error {
	var hash string
	if newPassword != "" {
		hashed, err := bcrypt.GenerateFromPassword([]byte(newPassword), bcrypt.DefaultCost)
		if err != nil {
			return err
		}
		hash = string(hashed)
	}
	return s.store.UpdateUserPassword(ctx, username, hash)
}

// Logout revokes a single session token from memory and SQLite.
func (s *Service) Logout(ctx context.Context, token string) error {
	if token == "" {
		return nil
	}
	s.mu.Lock()
	delete(s.tokens, token)
	s.mu.Unlock()
	return s.store.DeleteSession(ctx, token)
}

// InvalidateUserSessions revokes all session tokens for a user.
func (s *Service) InvalidateUserSessions(ctx context.Context, username string) error {
	s.mu.Lock()
	for tok, u := range s.tokens {
		if u == username {
			delete(s.tokens, tok)
		}
	}
	s.mu.Unlock()
	return s.store.DeleteSessionsForUser(ctx, username)
}

// TokenFromRequest extracts the bearer or query-param token from an HTTP request.
func TokenFromRequest(r *http.Request) string {
	if tok := r.URL.Query().Get("token"); tok != "" {
		return tok
	}
	authHeader := r.Header.Get("Authorization")
	if strings.HasPrefix(authHeader, "Bearer ") {
		return strings.TrimPrefix(authHeader, "Bearer ")
	}
	return ""
}

// AuthenticateRequest resolves a user from Bearer token, ?token= query param, or Basic Auth.
func (s *Service) AuthenticateRequest(r *http.Request) (string, error) {
	if tok := r.URL.Query().Get("token"); tok != "" {
		if username, ok := s.lookupToken(r.Context(), tok); ok {
			return username, nil
		}
	}

	authHeader := r.Header.Get("Authorization")
	if strings.HasPrefix(authHeader, "Bearer ") {
		tok := strings.TrimPrefix(authHeader, "Bearer ")
		if username, ok := s.lookupToken(r.Context(), tok); ok {
			return username, nil
		}
		return "", ErrInvalidCredentials
	}

	if strings.HasPrefix(authHeader, "Basic ") {
		raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(authHeader, "Basic "))
		if err != nil {
			return "", ErrInvalidCredentials
		}
		parts := strings.SplitN(string(raw), ":", 2)
		if len(parts) != 2 {
			return "", ErrInvalidCredentials
		}
		username, password := parts[0], parts[1]
		u, err := s.store.GetUser(r.Context(), username)
		if err != nil {
			return "", ErrInvalidCredentials
		}
		if u.HasPassword {
			if err := bcrypt.CompareHashAndPassword([]byte(u.PasswordHash), []byte(password)); err != nil {
				return "", ErrInvalidCredentials
			}
		}
		_ = s.ensureUserDirs(username)
		return u.Username, nil
	}

	return "", ErrInvalidCredentials
}

// Middleware enforces authentication on protected HTTP routes.
func (s *Service) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		username, err := s.AuthenticateRequest(r)
		if err != nil {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = w.Write([]byte(`{"error":"unauthorized"}`))
			return
		}
		ctx := context.WithValue(r.Context(), userCtxKey, username)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// UsernameFromContext extracts the authenticated username from request context.
func UsernameFromContext(ctx context.Context) string {
	v, _ := ctx.Value(userCtxKey).(string)
	return v
}

func (s *Service) lookupToken(ctx context.Context, tok string) (string, bool) {
	s.mu.RLock()
	u, ok := s.tokens[tok]
	s.mu.RUnlock()
	if ok {
		return u, true
	}

	u, err := s.store.GetSessionUsername(ctx, tok)
	if err != nil {
		return "", false
	}
	s.mu.Lock()
	s.tokens[tok] = u
	s.mu.Unlock()
	return u, true
}

func (s *Service) ensureUserDirs(username string) error {
	return os.MkdirAll(filepath.Join(s.usersDir, username, "playlists"), 0o755)
}

func generateToken() (string, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}
