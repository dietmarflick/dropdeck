package playlist

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/dropdeck/backend/internal/db"
)

var ErrNotFound = errors.New("playlist not found")

// Playlist is the persisted JSON representation stored per user.
type Playlist struct {
	ID           string    `json:"id"`
	Username     string    `json:"username"`
	Name         string    `json:"name"`
	TrackSHA256s []string  `json:"track_sha256s"`
	UpdatedAt    time.Time `json:"updated_at"`
}

// PlaylistDetail includes resolved Track metadata for each entry.
type PlaylistDetail struct {
	Playlist
	Tracks []db.Track `json:"tracks"`
}

// Service manages per-user JSON playlist files and keeps the SQLite search index synced.
type Service struct {
	store    *db.Store
	usersDir string
}

func NewService(store *db.Store, usersDir string) *Service {
	return &Service{store: store, usersDir: usersDir}
}

func (s *Service) userPlaylistsDir(username string) string {
	return filepath.Join(s.usersDir, username, "playlists")
}

func (s *Service) playlistPath(username, id string) string {
	return filepath.Join(s.userPlaylistsDir(username), id+".json")
}

func (s *Service) Create(ctx context.Context, username, name string, trackSHA256s []string) (PlaylistDetail, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return PlaylistDetail{}, errors.New("playlist name is required")
	}
	if trackSHA256s == nil {
		trackSHA256s = []string{}
	}

	id, err := newID()
	if err != nil {
		return PlaylistDetail{}, err
	}

	pl := Playlist{
		ID:           id,
		Username:     username,
		Name:         name,
		TrackSHA256s: trackSHA256s,
		UpdatedAt:    time.Now().UTC(),
	}
	if err := s.saveFile(pl); err != nil {
		return PlaylistDetail{}, err
	}
	if err := s.syncIndex(ctx, pl); err != nil {
		return PlaylistDetail{}, err
	}
	return s.Get(ctx, username, id)
}

func (s *Service) Get(ctx context.Context, username, id string) (PlaylistDetail, error) {
	raw, err := os.ReadFile(s.playlistPath(username, id))
	if errors.Is(err, os.ErrNotExist) {
		return PlaylistDetail{}, ErrNotFound
	}
	if err != nil {
		return PlaylistDetail{}, err
	}

	var pl Playlist
	if err := json.Unmarshal(raw, &pl); err != nil {
		return PlaylistDetail{}, fmt.Errorf("decode playlist: %w", err)
	}

	tracks := make([]db.Track, 0, len(pl.TrackSHA256s))
	for _, sha := range pl.TrackSHA256s {
		t, err := s.store.GetTrack(ctx, sha)
		if err == nil {
			tracks = append(tracks, t)
		}
	}

	return PlaylistDetail{
		Playlist: pl,
		Tracks:   tracks,
	}, nil
}

func (s *Service) Update(ctx context.Context, username, id, name string, trackSHA256s []string) (PlaylistDetail, error) {
	existing, err := s.Get(ctx, username, id)
	if err != nil {
		return PlaylistDetail{}, err
	}

	if strings.TrimSpace(name) != "" {
		existing.Name = strings.TrimSpace(name)
	}
	if trackSHA256s != nil {
		existing.TrackSHA256s = trackSHA256s
	}
	existing.UpdatedAt = time.Now().UTC()

	if err := s.saveFile(existing.Playlist); err != nil {
		return PlaylistDetail{}, err
	}
	if err := s.syncIndex(ctx, existing.Playlist); err != nil {
		return PlaylistDetail{}, err
	}
	return s.Get(ctx, username, id)
}

func (s *Service) Delete(ctx context.Context, username, id string) error {
	err := os.Remove(s.playlistPath(username, id))
	if errors.Is(err, os.ErrNotExist) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	return s.store.DeletePlaylistIndex(ctx, id, username)
}

func (s *Service) List(ctx context.Context, username, q string) ([]db.PlaylistSummary, error) {
	return s.store.ListPlaylists(ctx, username, q)
}

func (s *Service) saveFile(pl Playlist) error {
	dir := s.userPlaylistsDir(pl.Username)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(pl, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(s.playlistPath(pl.Username, pl.ID), data, 0o644)
}

func (s *Service) syncIndex(ctx context.Context, pl Playlist) error {
	return s.store.UpsertPlaylistIndex(ctx, db.PlaylistSummary{
		ID:         pl.ID,
		Username:   pl.Username,
		Name:       pl.Name,
		TrackCount: len(pl.TrackSHA256s),
		UpdatedAt:  pl.UpdatedAt,
	})
}

func newID() (string, error) {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}
