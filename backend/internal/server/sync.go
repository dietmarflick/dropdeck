package server

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/player"
	ddsync "github.com/dropdeck/backend/internal/sync"
)

func (s *Server) handleSyncClock(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"server_time_ms": time.Now().UnixMilli(),
	})
}

func (s *Server) handleSyncManifest(w http.ResponseWriter, r *http.Request) {
	if s.sync == nil {
		writeError(w, http.StatusServiceUnavailable, "sync service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	q := r.URL.Query()
	parseBool := func(key string, fallback bool) bool {
		v := strings.ToLower(strings.TrimSpace(q.Get(key)))
		if v == "" {
			return fallback
		}
		return v == "1" || v == "true"
	}
	manifest, err := s.sync.BuildManifest(
		r.Context(),
		username,
		parseBool("playlists", true),
		parseBool("stars", true),
		parseBool("hidden", true),
		parseBool("radio", false),
		parseBool("analysis", false),
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, manifest)
}

func (s *Server) handleSyncPeers(w http.ResponseWriter, r *http.Request) {
	if s.sync == nil {
		writeJSON(w, http.StatusOK, map[string]any{
			"job":   ddsync.SyncJobState{Status: "idle"},
			"peers": []db.SyncPeer{},
		})
		return
	}
	writeJSON(w, http.StatusOK, s.sync.State(r.Context()))
}

func (s *Server) handleDeleteSyncPeer(w http.ResponseWriter, r *http.Request) {
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeError(w, http.StatusBadRequest, "peer id is required")
		return
	}
	deleted, err := s.store.DeleteSyncPeer(r.Context(), id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if !deleted {
		writeError(w, http.StatusNotFound, "peer not found")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "id": id})
}

func (s *Server) handleSyncPull(w http.ResponseWriter, r *http.Request) {
	if s.sync == nil {
		writeError(w, http.StatusServiceUnavailable, "sync service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	var req ddsync.PullRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	job, err := s.sync.StartPullSync(username, req)
	if errors.Is(err, ddsync.ErrSyncInProgress) {
		writeError(w, http.StatusConflict, err.Error())
		return
	}
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusAccepted, job)
}

func (s *Server) handleSyncCancel(w http.ResponseWriter, r *http.Request) {
	if s.sync != nil {
		s.sync.CancelSync()
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleSyncMultiRoom(w http.ResponseWriter, r *http.Request) {
	if s.sync == nil {
		writeError(w, http.StatusServiceUnavailable, "sync service unavailable")
		return
	}
	var req struct {
		PeerIDs   []string `json:"peer_ids"`
		Enabled   bool     `json:"enabled"`
		PeerName  string   `json:"peer_name,omitempty"`
		PeerURL   string   `json:"peer_url,omitempty"`
		PeerToken string   `json:"peer_token,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	var (
		snap ddsync.MultiRoomSnapshot
		err  error
	)
	if req.PeerURL != "" && len(req.PeerIDs) == 1 {
		snap, err = s.sync.EnableMultiRoomPeer(r.Context(), req.PeerIDs[0], req.PeerName, req.PeerURL, req.PeerToken, req.Enabled)
	} else {
		snap, err = s.sync.SetMultiRoom(r.Context(), req.PeerIDs, req.Enabled)
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, snap)
}

func (s *Server) handleSyncMultiRoomCommand(w http.ResponseWriter, r *http.Request) {
	if s.sync == nil {
		writeError(w, http.StatusServiceUnavailable, "sync service unavailable")
		return
	}
	var cmd ddsync.RemoteCommand
	if err := json.NewDecoder(r.Body).Decode(&cmd); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.sync.ApplyRemoteCommand(r.Context(), cmd); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerTransfer(w http.ResponseWriter, r *http.Request) {
	var req struct {
		TrackSHA256s []string           `json:"track_sha256s"`
		StartIndex   int                `json:"start_index"`
		PositionMs   int64              `json:"position_ms"`
		Resume       bool               `json:"resume"`
		Shuffle      *bool              `json:"shuffle"`
		Repeat       *player.RepeatMode `json:"repeat"`
		Gapless      *bool              `json:"gapless"`
		Optimize     *bool              `json:"optimize"`
		EQPreset     *player.EQPreset   `json:"eq_preset"`
		EQBands      *player.EQBands    `json:"eq_bands"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}

	tracks := make([]db.Track, 0, len(req.TrackSHA256s))
	startIndex := req.StartIndex
	skipped := 0
	for i, raw := range req.TrackSHA256s {
		sha := strings.ToLower(strings.TrimSpace(raw))
		if sha == "" {
			continue
		}
		tr, err := s.store.GetTrack(r.Context(), sha)
		if errors.Is(err, db.ErrNotFound) {
			skipped++
			if i < req.StartIndex && startIndex > 0 {
				startIndex--
			}
			continue
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		tracks = append(tracks, tr)
	}

	if err := s.player.SetMode(req.Shuffle, req.Repeat, req.Gapless, req.Optimize); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if req.EQPreset != nil {
		if setter, ok := s.player.(interface{ SetEQPreset(player.EQPreset) error }); ok {
			_ = setter.SetEQPreset(*req.EQPreset)
		}
	}
	if req.EQBands != nil {
		if setter, ok := s.player.(interface{ SetEQBands(player.EQBands) error }); ok {
			_ = setter.SetEQBands(*req.EQBands)
		}
	}

	if loader, ok := s.player.(interface {
		LoadQueueAt([]db.Track, int, int64, bool) error
	}); ok {
		if err := loader.LoadQueueAt(tracks, startIndex, req.PositionMs, req.Resume); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	} else if err := s.player.ReplaceQueueAndPlayAt(tracks, startIndex); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	} else if req.PositionMs > 0 {
		_ = s.player.SeekTo(req.PositionMs)
		if !req.Resume {
			_ = s.player.Pause()
		}
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"state":          s.player.State(),
		"matched_tracks": len(tracks),
		"skipped_tracks": skipped,
	})
}
