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
	"regexp"
	"strings"
	"time"

	"github.com/dropdeck/backend/internal/db"
)

var (
	ErrNotFound    = errors.New("playlist not found")
	ErrInvalidName = errors.New("playlist name is required")
	idPattern      = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,64}$`)
)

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

func (s *Service) playlistPath(username, id string) (string, error) {
	if !idPattern.MatchString(id) {
		return "", ErrNotFound
	}
	return filepath.Join(s.userPlaylistsDir(username), id+".json"), nil
}

func (s *Service) Create(ctx context.Context, username, name string, trackSHA256s []string) (PlaylistDetail, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return PlaylistDetail{}, ErrInvalidName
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
	path, err := s.playlistPath(username, id)
	if err != nil {
		return PlaylistDetail{}, err
	}
	raw, err := os.ReadFile(path)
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
	path, err := s.playlistPath(username, id)
	if err != nil {
		return err
	}
	err = os.Remove(path)
	if errors.Is(err, os.ErrNotExist) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	if err := s.store.DeletePlaylistIndex(ctx, id, username); err != nil {
		return err
	}
	_ = s.store.RecordTombstone(ctx, db.SyncTombstone{
		EntityType: db.TombstonePlaylist,
		EntityID:   id,
		Scope:      username,
		DeletedAt:  time.Now().UTC(),
		DeletedBy:  username,
	})
	return nil
}

// UpsertFromSync writes a playlist received during server-to-server sync if it is newer
// than any existing local copy, and clears any older deletion tombstone.
func (s *Service) UpsertFromSync(ctx context.Context, pl Playlist) (bool, error) {
	if !idPattern.MatchString(pl.ID) || strings.TrimSpace(pl.Name) == "" || strings.TrimSpace(pl.Username) == "" {
		return false, ErrInvalidName
	}
	pl.Name = strings.TrimSpace(pl.Name)
	pl.Username = strings.TrimSpace(pl.Username)
	if pl.TrackSHA256s == nil {
		pl.TrackSHA256s = []string{}
	}
	if pl.UpdatedAt.IsZero() {
		pl.UpdatedAt = time.Now().UTC()
	}

	if existing, err := s.Get(ctx, pl.Username, pl.ID); err == nil {
		if !pl.UpdatedAt.After(existing.UpdatedAt) {
			return false, nil
		}
	}
	if err := s.saveFile(pl); err != nil {
		return false, err
	}
	if err := s.syncIndex(ctx, pl); err != nil {
		return false, err
	}
	_ = s.store.ClearTombstone(ctx, db.TombstonePlaylist, pl.ID, pl.Username)
	return true, nil
}

func (s *Service) List(ctx context.Context, username, q string) ([]db.PlaylistSummary, error) {
	return s.store.ListPlaylists(ctx, username, q)
}

// SyncAllFromDisk scans per-user playlist JSON files on disk and ensures the SQLite index is up to date.
func (s *Service) SyncAllFromDisk(ctx context.Context) error {
	userEntries, err := os.ReadDir(s.usersDir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}

	for _, ue := range userEntries {
		if !ue.IsDir() {
			continue
		}
		username := ue.Name()
		if _, err := s.store.GetUser(ctx, username); err != nil {
			continue
		}
		plDir := s.userPlaylistsDir(username)
		files, err := os.ReadDir(plDir)
		if err != nil {
			continue
		}
		for _, f := range files {
			if f.IsDir() || !strings.HasSuffix(f.Name(), ".json") {
				continue
			}
			raw, err := os.ReadFile(filepath.Join(plDir, f.Name()))
			if err != nil {
				continue
			}
			var pl Playlist
			if err := json.Unmarshal(raw, &pl); err != nil {
				continue
			}
			if !idPattern.MatchString(pl.ID) || pl.Name == "" {
				continue
			}
			pl.Username = username
			_ = s.syncIndex(ctx, pl)
		}
	}
	return nil
}

// PruneMissingTracks removes any deleted track SHA-256s from all user playlist files
// and updates the SQLite playlist index track counts.
func (s *Service) PruneMissingTracks(ctx context.Context, removedSHAs map[string]struct{}) error {
	if len(removedSHAs) == 0 {
		return nil
	}
	entries, err := os.ReadDir(s.usersDir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		username := entry.Name()
		plDir := s.userPlaylistsDir(username)
		files, err := os.ReadDir(plDir)
		if err != nil {
			continue
		}
		for _, f := range files {
			if f.IsDir() || !strings.HasSuffix(f.Name(), ".json") {
				continue
			}
			raw, err := os.ReadFile(filepath.Join(plDir, f.Name()))
			if err != nil {
				continue
			}
			var pl Playlist
			if err := json.Unmarshal(raw, &pl); err != nil {
				continue
			}
			if !idPattern.MatchString(pl.ID) || pl.Name == "" {
				continue
			}
			filtered := make([]string, 0, len(pl.TrackSHA256s))
			changed := false
			for _, sha := range pl.TrackSHA256s {
				if _, gone := removedSHAs[sha]; gone {
					changed = true
					continue
				}
				filtered = append(filtered, sha)
			}
			if !changed {
				continue
			}
			pl.Username = username
			pl.TrackSHA256s = filtered
			pl.UpdatedAt = time.Now().UTC()
			if err := s.saveFile(pl); err != nil {
				return err
			}
			if err := s.syncIndex(ctx, pl); err != nil {
				return err
			}
		}
	}
	return nil
}

// ReplaceTrackSHA256s updates all users' playlist JSON files, replacing old SHA-256 keys
// with new SHA-256 values in place while preserving entry order.
func (s *Service) ReplaceTrackSHA256s(ctx context.Context, replacements map[string]string) error {
	if len(replacements) == 0 {
		return nil
	}
	norm := make(map[string]string, len(replacements))
	for oldSHA, newSHA := range replacements {
		o := strings.ToLower(strings.TrimSpace(oldSHA))
		n := strings.ToLower(strings.TrimSpace(newSHA))
		if o != "" && n != "" && o != n {
			norm[o] = n
		}
	}
	if len(norm) == 0 {
		return nil
	}

	userEntries, err := os.ReadDir(s.usersDir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}

	for _, ue := range userEntries {
		if !ue.IsDir() {
			continue
		}
		username := ue.Name()
		plDir := s.userPlaylistsDir(username)
		entries, err := os.ReadDir(plDir)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		for _, entry := range entries {
			if entry.IsDir() || !strings.HasSuffix(strings.ToLower(entry.Name()), ".json") {
				continue
			}
			fullPath := filepath.Join(plDir, entry.Name())
			raw, err := os.ReadFile(fullPath)
			if err != nil {
				continue
			}
			var pl Playlist
			if err := json.Unmarshal(raw, &pl); err != nil {
				continue
			}
			changed := false
			next := make([]string, len(pl.TrackSHA256s))
			for i, sha := range pl.TrackSHA256s {
				if replacement, ok := norm[strings.ToLower(strings.TrimSpace(sha))]; ok {
					next[i] = replacement
					changed = true
				} else {
					next[i] = sha
				}
			}
			if !changed {
				continue
			}
			pl.Username = username
			pl.TrackSHA256s = next
			pl.UpdatedAt = time.Now().UTC()
			if err := s.saveFile(pl); err != nil {
				return err
			}
			if err := s.syncIndex(ctx, pl); err != nil {
				return err
			}
		}
	}
	return nil
}

func (s *Service) saveFile(pl Playlist) error {
	dir := s.userPlaylistsDir(pl.Username)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	path, err := s.playlistPath(pl.Username, pl.ID)
	if err != nil {
		return err
	}
	data, err := json.MarshalIndent(pl, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".playlist-*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	if err := os.Rename(tmpPath, path); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	return nil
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
