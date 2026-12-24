package server

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"mime"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/cd"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/lyrics"
	"github.com/dropdeck/backend/internal/openapi"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
	"github.com/dropdeck/backend/internal/radio"
	ddsync "github.com/dropdeck/backend/internal/sync"
	"github.com/dropdeck/backend/internal/webui"
	"github.com/dropdeck/backend/internal/ws"
)

// ServerVersion is the semantic version reported by /api/health.
const ServerVersion = "0.9.0"

// Server wires all REST and WebSocket handlers.
type Server struct {
	store     *db.Store
	auth      *auth.Service
	library   *library.Service
	playlists *playlist.Service
	player    player.Player
	hub       *ws.Hub
	audioMode string
	cd        *cd.Service
	lyrics    *lyrics.Service
	radio     *radio.Service
	sync      *ddsync.Service
	webFS     fs.FS
}

func New(
	store *db.Store,
	authSvc *auth.Service,
	libSvc *library.Service,
	plSvc *playlist.Service,
	p player.Player,
	hub *ws.Hub,
	audioMode string,
) *Server {
	return &Server{
		store:     store,
		auth:      authSvc,
		library:   libSvc,
		playlists: plSvc,
		player:    p,
		hub:       hub,
		audioMode: audioMode,
		webFS:     webui.FS(),
	}
}

// SetCDService attaches an Audio CD service to the HTTP server.
func (s *Server) SetCDService(cdSvc *cd.Service) {
	s.cd = cdSvc
}

// SetLyricsService attaches a lyrics fetching/caching service to the HTTP server.
func (s *Server) SetLyricsService(lyricsSvc *lyrics.Service) {
	s.lyrics = lyricsSvc
}

// SetRadioService attaches an Internet Radio service to the HTTP server.
func (s *Server) SetRadioService(radioSvc *radio.Service) {
	s.radio = radioSvc
}

// SetSyncService attaches a server-to-server sync & multi-room service to the HTTP server.
func (s *Server) SetSyncService(syncSvc *ddsync.Service) {
	s.sync = syncSvc
}

// SetWebFS overrides the embedded web UI filesystem (primarily for testing).
func (s *Server) SetWebFS(fsys fs.FS) {
	s.webFS = fsys
}

// Handler returns the root http.Handler with routing and CORS middleware.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()

	// Public routes
	mux.HandleFunc("GET /api/health", s.handleHealth)
	mux.HandleFunc("GET /api/openapi.yaml", openapi.HandleSpecYAML)
	mux.HandleFunc("GET /api/docs", openapi.HandleSwaggerUI)
	mux.HandleFunc("GET /api/docs/{$}", openapi.HandleSwaggerUI)
	mux.HandleFunc("POST /api/auth/login", s.handleLogin)

	// Protected routes
	protected := http.NewServeMux()
	protected.HandleFunc("POST /api/auth/password", s.handleSetPassword)
	protected.HandleFunc("POST /api/auth/logout", s.handleLogout)

	protected.HandleFunc("POST /api/tracks/check", s.handleCheckTrack)
	protected.HandleFunc("POST /api/tracks/upload", s.handleUploadTrack)
	protected.HandleFunc("GET /api/tracks", s.handleListTracks)
	protected.HandleFunc("GET /api/tracks/most-played", s.handleListMostPlayedTracks)
	protected.HandleFunc("PATCH /api/tracks/{sha256}", s.handleUpdateTrackMetadata)
	protected.HandleFunc("POST /api/tracks/metadata", s.handleBatchUpdateTrackMetadata)
	protected.HandleFunc("DELETE /api/tracks/{sha256}", s.handleDeleteTrack)
	protected.HandleFunc("POST /api/tracks/delete", s.handleDeleteTracks)
	protected.HandleFunc("GET /api/tracks/{sha256}/download", s.handleDownloadTrack)
	protected.HandleFunc("GET /api/tracks/{sha256}/cover", s.handleGetTrackCover)
	protected.HandleFunc("GET /api/tracks/{sha256}/lyrics", s.handleGetTrackLyrics)
	protected.HandleFunc("GET /api/artists", s.handleListArtists)
	protected.HandleFunc("GET /api/albums", s.handleListAlbums)
	protected.HandleFunc("POST /api/albums/delete", s.handleDeleteAlbum)
	protected.HandleFunc("GET /api/search", s.handleSearch)

	protected.HandleFunc("GET /api/library/stats", s.handleLibraryStats)
	protected.HandleFunc("GET /api/playlists", s.handleListPlaylists)
	protected.HandleFunc("POST /api/playlists", s.handleCreatePlaylist)
	protected.HandleFunc("GET /api/playlists/{id}", s.handleGetPlaylist)
	protected.HandleFunc("PUT /api/playlists/{id}", s.handleUpdatePlaylist)
	protected.HandleFunc("DELETE /api/playlists/{id}", s.handleDeletePlaylist)
	protected.HandleFunc("POST /api/playlists/{id}/play", s.handlePlayPlaylist)

	protected.HandleFunc("GET /api/stars", s.handleListStars)
	protected.HandleFunc("PUT /api/stars/{sha256}", s.handleSetStar)

	protected.HandleFunc("GET /api/hidden", s.handleListHidden)
	protected.HandleFunc("PUT /api/hidden", s.handleAddHidden)
	protected.HandleFunc("DELETE /api/hidden", s.handleDeleteHidden)

	protected.HandleFunc("GET /api/player/state", s.handlePlayerState)
	protected.HandleFunc("POST /api/player/play", s.handlePlayerPlay)
	protected.HandleFunc("POST /api/player/pause", s.handlePlayerPause)
	protected.HandleFunc("POST /api/player/resume", s.handlePlayerResume)
	protected.HandleFunc("POST /api/player/stop", s.handlePlayerStop)
	protected.HandleFunc("POST /api/player/next", s.handlePlayerNext)
	protected.HandleFunc("POST /api/player/previous", s.handlePlayerPrevious)
	protected.HandleFunc("POST /api/player/seek", s.handlePlayerSeek)
	protected.HandleFunc("POST /api/player/volume", s.handlePlayerVolume)
	protected.HandleFunc("POST /api/player/mode", s.handlePlayerMode)
	protected.HandleFunc("POST /api/player/queue", s.handlePlayerQueue)
	protected.HandleFunc("POST /api/player/transfer", s.handlePlayerTransfer)

	protected.HandleFunc("GET /api/sync/clock", s.handleSyncClock)
	protected.HandleFunc("GET /api/sync/manifest", s.handleSyncManifest)
	protected.HandleFunc("GET /api/sync/peers", s.handleSyncPeers)
	protected.HandleFunc("DELETE /api/sync/peers/{id}", s.handleDeleteSyncPeer)
	protected.HandleFunc("POST /api/sync/pull", s.handleSyncPull)
	protected.HandleFunc("POST /api/sync/cancel", s.handleSyncCancel)
	protected.HandleFunc("POST /api/sync/multiroom", s.handleSyncMultiRoom)
	protected.HandleFunc("POST /api/sync/multiroom/command", s.handleSyncMultiRoomCommand)

	protected.HandleFunc("GET /api/cd/state", s.handleCDState)
	protected.HandleFunc("POST /api/cd/lookup", s.handleCDLookup)
	protected.HandleFunc("POST /api/cd/reset", s.handleCDReset)
	protected.HandleFunc("GET /api/cd/cover", s.handleCDCover)
	protected.HandleFunc("POST /api/cd/play", s.handleCDPlay)
	protected.HandleFunc("POST /api/cd/eject", s.handleCDEject)
	protected.HandleFunc("POST /api/cd/import", s.handleCDImport)
	protected.HandleFunc("POST /api/cd/import/cancel", s.handleCDImportCancel)
	protected.HandleFunc("GET /api/cd/settings", s.handleCDGetSettings)
	protected.HandleFunc("PUT /api/cd/settings", s.handleCDUpdateSettings)

	protected.HandleFunc("GET /api/radio/search", s.handleRadioSearch)
	protected.HandleFunc("GET /api/radio/countries", s.handleRadioCountries)
	protected.HandleFunc("GET /api/radio/favorites", s.handleRadioFavorites)
	protected.HandleFunc("PUT /api/radio/favorites/{uuid}", s.handleRadioAddFavorite)
	protected.HandleFunc("DELETE /api/radio/favorites/{uuid}", s.handleRadioDeleteFavorite)
	protected.HandleFunc("POST /api/radio/play", s.handleRadioPlay)
	protected.HandleFunc("GET /api/radio/stations/{uuid}/favicon", s.handleRadioFavicon)

	protected.Handle("GET /api/ws", s.hub)

	mux.Handle("/api/", s.auth.Middleware(protected))
	if s.webFS != nil {
		mux.HandleFunc("/", s.handleWebUI)
	}
	return corsMiddleware(mux)
}

func (s *Server) handleWebUI(w http.ResponseWriter, r *http.Request) {
	if s.webFS == nil || strings.HasPrefix(r.URL.Path, "/api/") {
		http.NotFound(w, r)
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}

	cleanPath := strings.TrimPrefix(path.Clean("/"+r.URL.Path), "/")
	if cleanPath != "" && cleanPath != "." && cleanPath != "index.html" {
		if info, err := fs.Stat(s.webFS, cleanPath); err == nil && !info.IsDir() {
			http.FileServer(http.FS(s.webFS)).ServeHTTP(w, r)
			return
		}
	}

	f, err := s.webFS.Open("index.html")
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()

	rs, ok := f.(io.ReadSeeker)
	if !ok {
		data, err := io.ReadAll(f)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-cache")
		w.WriteHeader(http.StatusOK)
		if r.Method == http.MethodGet {
			_, _ = w.Write(data)
		}
		return
	}

	info, err := f.Stat()
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	http.ServeContent(w, r, "index.html", info.ModTime(), rs)
}

func corsMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, X-Filename")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"status":     "ok",
		"audio_mode": s.audioMode,
		"version":    ServerVersion,
	})
}

func (s *Server) handleLibraryStats(w http.ResponseWriter, r *http.Request) {
	stats, err := s.store.GetTrackAnalysisStats(r.Context(), player.AnalysisVersion)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"total_tracks":     stats.TotalTracks,
		"analyzed_tracks":  stats.AnalyzedTracks,
		"analysis_version": player.AnalysisVersion,
		"version":          ServerVersion,
		"audio_mode":       s.audioMode,
	})
}

func (s *Server) handleLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	token, user, err := s.auth.LoginOrRegister(r.Context(), req.Username, req.Password)
	if err != nil {
		status := http.StatusInternalServerError
		if errors.Is(err, auth.ErrInvalidUsername) {
			status = http.StatusBadRequest
		} else if errors.Is(err, auth.ErrInvalidCredentials) {
			status = http.StatusUnauthorized
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"token":        token,
		"username":     user.Username,
		"has_password": user.HasPassword,
	})
}

func (s *Server) handleSetPassword(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	var req struct {
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.auth.SetPassword(r.Context(), username, req.Password); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "has_password": req.Password != ""})
}

func (s *Server) handleLogout(w http.ResponseWriter, r *http.Request) {
	tok := auth.TokenFromRequest(r)
	if err := s.auth.Logout(r.Context(), tok); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleCheckTrack(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	var req struct {
		SHA256           string `json:"sha256"`
		OriginalFilename string `json:"original_filename"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || strings.TrimSpace(req.SHA256) == "" {
		writeError(w, http.StatusBadRequest, "sha256 is required")
		return
	}
	exists, track, err := s.library.CheckAndClaim(r.Context(), req.SHA256, username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if !exists {
		writeJSON(w, http.StatusOK, map[string]any{"exists": false})
		return
	}
	s.hub.BroadcastLibraryUpdated(track.SHA256)
	writeJSON(w, http.StatusOK, map[string]any{
		"exists": true,
		"track":  track,
	})
}

func (s *Server) handleUploadTrack(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())

	var (
		reader   io.Reader
		filename string
	)
	ct := r.Header.Get("Content-Type")
	if strings.HasPrefix(ct, "multipart/form-data") {
		if err := r.ParseMultipartForm(512 << 20); err != nil {
			writeError(w, http.StatusBadRequest, "invalid multipart form")
			return
		}
		file, header, err := r.FormFile("file")
		if err != nil {
			writeError(w, http.StatusBadRequest, "missing 'file' form field")
			return
		}
		defer file.Close()
		reader = file
		filename = header.Filename
	} else {
		filename = r.Header.Get("X-Filename")
		if filename == "" {
			filename = r.URL.Query().Get("filename")
		}
		if filename == "" {
			writeError(w, http.StatusBadRequest, "X-Filename header or filename query parameter required for raw upload")
			return
		}
		reader = r.Body
	}

	track, created, err := s.library.SaveUpload(r.Context(), reader, filename, username)
	if err != nil {
		if errors.Is(err, library.ErrUnsupportedFormat) {
			writeError(w, http.StatusUnsupportedMediaType, err.Error())
			return
		}
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	s.hub.BroadcastLibraryUpdated(track.SHA256)
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	writeJSON(w, status, map[string]any{
		"created": created,
		"track":   track,
	})
}

func (s *Server) handleListTracks(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	offset, _ := strconv.Atoi(q.Get("offset"))
	hiddenForUser := username
	if strings.EqualFold(q.Get("include_hidden"), "true") {
		hiddenForUser = ""
	}

	tracks, err := s.store.ListTracks(r.Context(), db.TrackFilter{
		Sort:          q.Get("sort"),
		Order:         q.Get("order"),
		UploadedBy:    q.Get("uploaded_by"),
		Artist:        q.Get("artist"),
		Album:         q.Get("album"),
		HiddenForUser: hiddenForUser,
		Limit:         limit,
		Offset:        offset,
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"tracks": tracks})
}

func (s *Server) handleListMostPlayedTracks(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	if limit <= 0 {
		limit = 50
	}
	tracks, err := s.store.ListMostPlayedTracks(r.Context(), username, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"tracks": tracks})
}

func (s *Server) setActivePlayerUser(r *http.Request) {
	if setter, ok := s.player.(interface{ SetActiveUser(string) }); ok {
		setter.SetActiveUser(auth.UsernameFromContext(r.Context()))
	}
}

func (s *Server) handleDownloadTrack(w http.ResponseWriter, r *http.Request) {
	sha := strings.ToLower(strings.TrimSpace(r.PathValue("sha256")))
	if sha == "" {
		writeError(w, http.StatusBadRequest, "sha256 is required")
		return
	}
	track, err := s.store.GetTrack(r.Context(), sha)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	filePath := s.library.TrackFilePath(track.SHA256, track.Ext)
	f, err := os.Open(filePath)
	if errors.Is(err, os.ErrNotExist) {
		writeError(w, http.StatusNotFound, "track file not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	defer f.Close()

	stat, err := f.Stat()
	if err != nil || stat.IsDir() {
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		writeError(w, http.StatusNotFound, "track file not found")
		return
	}

	filename := filepath.Base(strings.TrimSpace(track.OriginalFilename))
	if filename == "" || filename == "." || filename == ".." {
		title := strings.TrimSpace(track.Title)
		if title != "" {
			filename = title + track.Ext
		} else {
			filename = track.SHA256 + track.Ext
		}
	}
	if track.Ext != "" && !strings.HasSuffix(strings.ToLower(filename), strings.ToLower(track.Ext)) {
		filename += track.Ext
	}

	w.Header().Set("Content-Type", audioContentType(track.Ext))
	if disp := mime.FormatMediaType("attachment", map[string]string{"filename": filename}); disp != "" {
		w.Header().Set("Content-Disposition", disp)
	} else {
		w.Header().Set("Content-Disposition", `attachment; filename="`+track.SHA256+track.Ext+`"`)
	}
	w.Header().Set("X-Track-SHA256", track.SHA256)

	http.ServeContent(w, r, filename, stat.ModTime(), f)
}

func audioContentType(ext string) string {
	switch strings.ToLower(strings.TrimSpace(ext)) {
	case ".mp3":
		return "audio/mpeg"
	case ".flac":
		return "audio/flac"
	case ".ogg":
		return "audio/ogg"
	case ".opus":
		return "audio/opus"
	case ".m4a":
		return "audio/mp4"
	case ".wav":
		return "audio/wav"
	default:
		return "application/octet-stream"
	}
}

func (s *Server) handleGetTrackCover(w http.ResponseWriter, r *http.Request) {
	sha := r.PathValue("sha256")
	coverPath, contentType, err := s.library.GetCoverPath(r.Context(), sha)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "cover not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
	http.ServeFile(w, r, coverPath)
}

func (s *Server) handleGetTrackLyrics(w http.ResponseWriter, r *http.Request) {
	sha := strings.ToLower(strings.TrimSpace(r.PathValue("sha256")))
	track, err := s.store.GetTrack(r.Context(), sha)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	refresh := r.URL.Query().Get("refresh") == "1" || strings.EqualFold(r.URL.Query().Get("refresh"), "true")
	if s.lyrics != nil {
		res, err := s.lyrics.GetOrFetch(r.Context(), track, refresh)
		if err != nil && res.Status == "" {
			writeError(w, http.StatusBadGateway, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, res)
		return
	}

	cached, err := s.store.GetTrackLyrics(r.Context(), sha)
	if errors.Is(err, db.ErrNotFound) {
		writeJSON(w, http.StatusOK, db.TrackLyrics{
			TrackSHA256: sha,
			Source:      "lrclib",
			Status:      "not_found",
		})
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, cached)
}

func (s *Server) handleListArtists(w http.ResponseWriter, r *http.Request) {
	hiddenForUser := auth.UsernameFromContext(r.Context())
	if strings.EqualFold(r.URL.Query().Get("include_hidden"), "true") {
		hiddenForUser = ""
	}
	artists, err := s.store.ListArtistsForUser(r.Context(), hiddenForUser)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"artists": artists})
}

func (s *Server) handleListAlbums(w http.ResponseWriter, r *http.Request) {
	hiddenForUser := auth.UsernameFromContext(r.Context())
	if strings.EqualFold(r.URL.Query().Get("include_hidden"), "true") {
		hiddenForUser = ""
	}
	albums, err := s.store.ListAlbumsForUser(r.Context(), r.URL.Query().Get("artist"), hiddenForUser)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"albums": albums})
}

func (s *Server) handleUpdateTrackMetadata(w http.ResponseWriter, r *http.Request) {
	oldSHA := strings.ToLower(strings.TrimSpace(r.PathValue("sha256")))
	if oldSHA == "" {
		writeError(w, http.StatusBadRequest, "sha256 is required")
		return
	}
	var upd db.TrackMetadataUpdate
	if err := json.NewDecoder(r.Body).Decode(&upd); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if upd.Title == nil && upd.Artist == nil && upd.Album == nil && upd.AlbumArtist == nil {
		writeError(w, http.StatusBadRequest, "at least one metadata field is required")
		return
	}
	if upd.Title != nil && strings.TrimSpace(*upd.Title) == "" {
		writeError(w, http.StatusBadRequest, "title is required")
		return
	}

	_, updated, err := s.library.UpdateTrackMetadata(r.Context(), oldSHA, upd)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if errors.Is(err, db.ErrConflict) {
		writeError(w, http.StatusConflict, "another track with the same content already exists")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	if updated.SHA256 != oldSHA {
		_ = s.playlists.ReplaceTrackSHA256s(r.Context(), map[string]string{oldSHA: updated.SHA256})
	}
	s.player.ReplaceTrackInQueue(oldSHA, updated)
	s.hub.BroadcastLibraryUpdated(updated.SHA256)

	writeJSON(w, http.StatusOK, map[string]any{
		"old_sha256": oldSHA,
		"new_sha256": updated.SHA256,
		"track":      updated,
	})
}

func (s *Server) handleBatchUpdateTrackMetadata(w http.ResponseWriter, r *http.Request) {
	var req struct {
		SHA256s     []string `json:"sha256s"`
		Artist      *string  `json:"artist,omitempty"`
		Album       *string  `json:"album,omitempty"`
		AlbumArtist *string  `json:"album_artist,omitempty"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if len(req.SHA256s) == 0 {
		writeError(w, http.StatusBadRequest, "sha256s is required")
		return
	}
	if req.Artist == nil && req.Album == nil && req.AlbumArtist == nil {
		writeError(w, http.StatusBadRequest, "at least one metadata field is required")
		return
	}

	upd := db.TrackMetadataUpdate{
		Artist:      req.Artist,
		Album:       req.Album,
		AlbumArtist: req.AlbumArtist,
	}

	type failedEntry struct {
		SHA256 string `json:"sha256"`
		Error  string `json:"error"`
	}
	updated := make([]db.Track, 0, len(req.SHA256s))
	replacements := make(map[string]string)
	failed := []failedEntry{}

	seen := make(map[string]struct{}, len(req.SHA256s))
	for _, raw := range req.SHA256s {
		sha := strings.ToLower(strings.TrimSpace(raw))
		if sha == "" {
			continue
		}
		if _, dup := seen[sha]; dup {
			continue
		}
		seen[sha] = struct{}{}

		_, next, err := s.library.UpdateTrackMetadata(r.Context(), sha, upd)
		if err != nil {
			failed = append(failed, failedEntry{SHA256: sha, Error: err.Error()})
			continue
		}
		updated = append(updated, next)
		if next.SHA256 != sha {
			replacements[sha] = next.SHA256
		}
		s.player.ReplaceTrackInQueue(sha, next)
	}

	if len(replacements) > 0 {
		_ = s.playlists.ReplaceTrackSHA256s(r.Context(), replacements)
	}
	if len(updated) > 0 {
		s.hub.BroadcastLibraryUpdated("")
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"updated":      updated,
		"replacements": replacements,
		"failed":       failed,
	})
}

func (s *Server) handleDeleteTrack(w http.ResponseWriter, r *http.Request) {
	sha := strings.ToLower(strings.TrimSpace(r.PathValue("sha256")))
	if sha == "" {
		writeError(w, http.StatusBadRequest, "sha256 is required")
		return
	}
	deleted, err := s.store.DeleteTracksBySHA256(r.Context(), []string{sha})
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if len(deleted) == 0 {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	s.finalizeDeletedTracks(r.Context(), deleted)
	writeJSON(w, http.StatusOK, map[string]any{
		"deleted": len(deleted),
		"sha256s": []string{deleted[0].SHA256},
	})
}

func (s *Server) handleDeleteTracks(w http.ResponseWriter, r *http.Request) {
	var req struct {
		SHA256s []string `json:"sha256s"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if len(req.SHA256s) == 0 {
		writeError(w, http.StatusBadRequest, "sha256s is required")
		return
	}
	deleted, err := s.store.DeleteTracksBySHA256(r.Context(), req.SHA256s)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	shas := s.finalizeDeletedTracks(r.Context(), deleted)
	writeJSON(w, http.StatusOK, map[string]any{
		"deleted": len(deleted),
		"sha256s": shas,
	})
}

func (s *Server) handleDeleteAlbum(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Album       string `json:"album"`
		AlbumArtist string `json:"album_artist"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if strings.TrimSpace(req.Album) == "" {
		writeError(w, http.StatusBadRequest, "album is required")
		return
	}
	deleted, err := s.store.DeleteAlbumTracks(r.Context(), req.Album, req.AlbumArtist)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	shas := s.finalizeDeletedTracks(r.Context(), deleted)
	writeJSON(w, http.StatusOK, map[string]any{
		"deleted": len(deleted),
		"sha256s": shas,
	})
}

func (s *Server) finalizeDeletedTracks(ctx context.Context, deleted []db.Track) []string {
	shas := make([]string, 0, len(deleted))
	if len(deleted) == 0 {
		return shas
	}
	removedSet := make(map[string]struct{}, len(deleted))
	for _, t := range deleted {
		sha := strings.ToLower(t.SHA256)
		shas = append(shas, sha)
		removedSet[sha] = struct{}{}
	}
	if s.player != nil {
		s.player.RemoveTracksBySHA256(shas)
	}
	if s.playlists != nil {
		_ = s.playlists.PruneMissingTracks(ctx, removedSet)
	}
	for _, t := range deleted {
		_ = s.library.DeleteTrackFiles(t.SHA256, t.Ext)
	}
	if s.hub != nil {
		s.hub.BroadcastLibraryUpdated("")
	}
	return shas
}

func (s *Server) handleSearch(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	q := r.URL.Query()
	includeHidden := strings.EqualFold(q.Get("include_hidden"), "true")
	res, err := s.store.SearchWithOptions(
		r.Context(),
		username,
		q.Get("q"),
		q.Get("artist"),
		q.Get("album"),
		q.Get("uploaded_by"),
		includeHidden,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleListPlaylists(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	pls, err := s.playlists.List(r.Context(), username, r.URL.Query().Get("q"))
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"playlists": pls})
}

func (s *Server) handleCreatePlaylist(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	var req struct {
		Name         string   `json:"name"`
		TrackSHA256s []string `json:"track_sha256s"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	pl, err := s.playlists.Create(r.Context(), username, req.Name, req.TrackSHA256s)
	if err != nil {
		status := http.StatusInternalServerError
		if errors.Is(err, playlist.ErrInvalidName) {
			status = http.StatusBadRequest
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusCreated, pl)
}

func (s *Server) handleGetPlaylist(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	id := r.PathValue("id")
	pl, err := s.playlists.Get(r.Context(), username, id)
	if errors.Is(err, playlist.ErrNotFound) {
		writeError(w, http.StatusNotFound, "playlist not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, pl)
}

func (s *Server) handleUpdatePlaylist(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	id := r.PathValue("id")
	var req struct {
		Name         string   `json:"name"`
		TrackSHA256s []string `json:"track_sha256s"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	pl, err := s.playlists.Update(r.Context(), username, id, req.Name, req.TrackSHA256s)
	if errors.Is(err, playlist.ErrNotFound) {
		writeError(w, http.StatusNotFound, "playlist not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, pl)
}

func (s *Server) handleDeletePlaylist(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	id := r.PathValue("id")
	err := s.playlists.Delete(r.Context(), username, id)
	if errors.Is(err, playlist.ErrNotFound) {
		writeError(w, http.StatusNotFound, "playlist not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": true})
}

func (s *Server) handlePlayPlaylist(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	s.setActivePlayerUser(r)
	id := r.PathValue("id")
	var req struct {
		ReplaceQueue *bool `json:"replace_queue"`
		StartIndex   int   `json:"start_index"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)

	pl, err := s.playlists.Get(r.Context(), username, id)
	if errors.Is(err, playlist.ErrNotFound) {
		writeError(w, http.StatusNotFound, "playlist not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}

	replace := true
	if req.ReplaceQueue != nil {
		replace = *req.ReplaceQueue
	}

	if replace {
		if err := s.player.ReplaceQueueAndPlayAt(pl.Tracks, req.StartIndex); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	} else {
		if err := s.player.QueueAdd(pl.Tracks...); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerState(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerPlay(w http.ResponseWriter, r *http.Request) {
	var req struct {
		SHA256 string `json:"sha256"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)

	if strings.TrimSpace(req.SHA256) == "" {
		if err := s.player.Resume(); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, s.player.State())
		return
	}

	sha := strings.TrimSpace(req.SHA256)
	if strings.HasPrefix(sha, "radio:") && s.radio != nil {
		username := auth.UsernameFromContext(r.Context())
		st, err := s.radio.PlayByUUID(r.Context(), username, strings.TrimPrefix(sha, "radio:"))
		if errors.Is(err, radio.ErrStationNotFound) {
			writeError(w, http.StatusNotFound, "radio station not found")
			return
		}
		if err != nil {
			writeError(w, http.StatusBadGateway, err.Error())
			return
		}
		writeJSON(w, http.StatusOK, st)
		return
	}

	track, err := s.store.GetTrack(r.Context(), sha)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.setActivePlayerUser(r)
	if err := s.player.PlayTrack(track); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerPause(w http.ResponseWriter, r *http.Request) {
	if err := s.player.Pause(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerResume(w http.ResponseWriter, r *http.Request) {
	s.setActivePlayerUser(r)
	if err := s.player.Resume(); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerStop(w http.ResponseWriter, r *http.Request) {
	if err := s.player.Stop(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerNext(w http.ResponseWriter, r *http.Request) {
	s.setActivePlayerUser(r)
	if err := s.player.Next(); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerPrevious(w http.ResponseWriter, r *http.Request) {
	s.setActivePlayerUser(r)
	if err := s.player.Previous(); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerSeek(w http.ResponseWriter, r *http.Request) {
	var req struct {
		PositionMs int64 `json:"position_ms"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.player.SeekTo(req.PositionMs); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerVolume(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Volume float64 `json:"volume"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.player.SetVolume(req.Volume); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerMode(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Shuffle  *bool              `json:"shuffle"`
		Repeat   *player.RepeatMode `json:"repeat"`
		Gapless  *bool              `json:"gapless"`
		Optimize *bool              `json:"optimize"`
		EQPreset *player.EQPreset   `json:"eq_preset"`
		EQBands  *player.EQBands    `json:"eq_bands"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if err := s.player.SetMode(req.Shuffle, req.Repeat, req.Gapless, req.Optimize); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if req.EQPreset != nil {
		if setter, ok := s.player.(interface{ SetEQPreset(player.EQPreset) error }); ok {
			if err := setter.SetEQPreset(*req.EQPreset); err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
		}
	}
	if req.EQBands != nil {
		if setter, ok := s.player.(interface{ SetEQBands(player.EQBands) error }); ok {
			if err := setter.SetEQBands(*req.EQBands); err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
		}
	}
	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handlePlayerQueue(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Action       string   `json:"action"`
		SHA256       string   `json:"sha256"`
		Index        int      `json:"index"`
		TrackSHA256s []string `json:"track_sha256s"`
		StartIndex   int      `json:"start_index"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}

	switch req.Action {
	case "clear":
		if err := s.player.QueueClear(); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	case "remove":
		if err := s.player.QueueRemove(req.Index); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
	case "replace":
		tracks := make([]db.Track, 0, len(req.TrackSHA256s))
		for _, sha := range req.TrackSHA256s {
			tr, err := s.store.GetTrack(r.Context(), strings.TrimSpace(sha))
			if errors.Is(err, db.ErrNotFound) {
				continue
			}
			if err != nil {
				writeError(w, http.StatusInternalServerError, err.Error())
				return
			}
			tracks = append(tracks, tr)
		}
		s.setActivePlayerUser(r)
		if err := s.player.ReplaceQueueAndPlayAt(tracks, req.StartIndex); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	case "add", "play_next":
		track, err := s.store.GetTrack(r.Context(), strings.TrimSpace(req.SHA256))
		if errors.Is(err, db.ErrNotFound) {
			writeError(w, http.StatusNotFound, "track not found")
			return
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
		if req.Action == "play_next" {
			err = s.player.QueuePlayNext(track)
		} else {
			err = s.player.QueueAdd(track)
		}
		if err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	default:
		writeError(w, http.StatusBadRequest, "unsupported queue action")
		return
	}

	writeJSON(w, http.StatusOK, s.player.State())
}

func (s *Server) handleListStars(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	tracks, err := s.store.ListStarredTracks(r.Context(), username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"tracks": tracks})
}

func (s *Server) handleSetStar(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	sha := strings.ToLower(strings.TrimSpace(r.PathValue("sha256")))
	var req struct {
		Starred bool `json:"starred"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	err := s.store.SetTrackStar(r.Context(), username, sha, req.Starred)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"sha256":  sha,
		"starred": req.Starred,
	})
}

func (s *Server) handleListHidden(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	items, err := s.store.ListHiddenItems(r.Context(), username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

func (s *Server) handleAddHidden(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	var req db.HiddenItem
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	item, err := s.store.AddHiddenItem(r.Context(), username, req)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "track not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, item)
}

func (s *Server) handleDeleteHidden(w http.ResponseWriter, r *http.Request) {
	username := auth.UsernameFromContext(r.Context())
	var req db.HiddenItem
	q := r.URL.Query()
	if q.Get("kind") != "" {
		req = db.HiddenItem{
			Kind:        q.Get("kind"),
			Key:         q.Get("key"),
			SHA256:      q.Get("sha256"),
			Album:       q.Get("album"),
			AlbumArtist: q.Get("album_artist"),
			Artist:      q.Get("artist"),
		}
	} else if r.Body != nil {
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil && !errors.Is(err, io.EOF) {
			writeError(w, http.StatusBadRequest, "invalid json")
			return
		}
	}
	removed, err := s.store.DeleteHiddenItem(r.Context(), username, req)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"removed": removed})
}

func (s *Server) handleCDState(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeJSON(w, http.StatusOK, cd.CDState{
			Status:   "no_drive",
			Releases: []cd.ReleaseOption{},
			Tracks:   []cd.CDTrack{},
		})
		return
	}
	writeJSON(w, http.StatusOK, s.cd.State())
}

func (s *Server) handleCDLookup(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	var req struct {
		ReleaseID string `json:"release_id"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	st, err := s.cd.RefreshLookup(r.Context(), strings.TrimSpace(req.ReleaseID))
	if err != nil {
		status := http.StatusInternalServerError
		if errors.Is(err, cd.ErrNoDisc) {
			status = http.StatusNotFound
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleCDReset(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	st, err := s.cd.ResetMetadata()
	if err != nil {
		status := http.StatusInternalServerError
		if errors.Is(err, cd.ErrNoDisc) {
			status = http.StatusNotFound
		} else if errors.Is(err, cd.ErrImportInProgress) {
			status = http.StatusConflict
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleCDCover(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusNotFound, "cover not found")
		return
	}
	discID := strings.TrimSpace(r.URL.Query().Get("disc_id"))
	coverPath, contentType, err := s.cd.GetCoverPath(discID)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "cover not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "no-cache")
	http.ServeFile(w, r, coverPath)
}

func (s *Server) handleCDPlay(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	var req struct {
		TrackNumber int `json:"track_number"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	if req.TrackNumber <= 0 {
		req.TrackNumber = 1
	}
	st, err := s.cd.PlayTrack(req.TrackNumber)
	if err != nil {
		status := http.StatusInternalServerError
		if errors.Is(err, cd.ErrImportInProgress) {
			status = http.StatusConflict
		} else if errors.Is(err, cd.ErrNoDisc) {
			status = http.StatusNotFound
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleCDEject(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	if err := s.cd.Eject(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, s.cd.State())
}

func (s *Server) handleCDImport(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	var req cd.ImportRequest
	if r.Body != nil {
		_ = json.NewDecoder(r.Body).Decode(&req)
	}
	st, err := s.cd.StartImport(req, username)
	if err != nil {
		status := http.StatusBadRequest
		if errors.Is(err, cd.ErrImportInProgress) {
			status = http.StatusConflict
		} else if errors.Is(err, cd.ErrNoDisc) {
			status = http.StatusNotFound
		}
		writeError(w, status, err.Error())
		return
	}
	writeJSON(w, http.StatusAccepted, st)
}

func (s *Server) handleCDImportCancel(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	writeJSON(w, http.StatusOK, s.cd.CancelImport())
}

func (s *Server) handleCDGetSettings(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	settings, ffOK := s.cd.Settings()
	writeJSON(w, http.StatusOK, map[string]any{
		"format":           settings.Format,
		"bitrate_kbps":     settings.BitrateKbps,
		"tag":              settings.Tag,
		"device":           settings.Device,
		"ffmpeg_available": ffOK,
	})
}

func (s *Server) handleCDUpdateSettings(w http.ResponseWriter, r *http.Request) {
	if s.cd == nil {
		writeError(w, http.StatusServiceUnavailable, "CD service unavailable")
		return
	}
	var req cd.ImportSettings
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	updated, err := s.cd.UpdateSettings(r.Context(), req)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	_, ffOK := s.cd.Settings()
	writeJSON(w, http.StatusOK, map[string]any{
		"format":           updated.Format,
		"bitrate_kbps":     updated.BitrateKbps,
		"tag":              updated.Tag,
		"device":           updated.Device,
		"ffmpeg_available": ffOK,
	})
}

func (s *Server) handleRadioSearch(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	offset, _ := strconv.Atoi(q.Get("offset"))

	stations, err := s.radio.Search(r.Context(), radio.SearchOptions{
		Query:       q.Get("q"),
		Scope:       q.Get("scope"),
		CountryCode: q.Get("country"),
		Limit:       limit,
		Offset:      offset,
	})
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"stations": stations})
}

func (s *Server) handleRadioCountries(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	countries, err := s.radio.ListCountries(r.Context())
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"countries": countries})
}

func (s *Server) handleRadioFavorites(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	stations, err := s.radio.ListFavorites(r.Context(), username)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"stations": stations})
}

func (s *Server) handleRadioAddFavorite(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	uuid := strings.TrimSpace(r.PathValue("uuid"))
	var st db.RadioStation
	if err := json.NewDecoder(r.Body).Decode(&st); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}
	if uuid != "" {
		st.StationUUID = uuid
	}
	saved, err := s.radio.AddFavorite(r.Context(), username, st)
	if errors.Is(err, radio.ErrInvalidStation) {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"station": saved})
}

func (s *Server) handleRadioDeleteFavorite(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	uuid := strings.TrimSpace(r.PathValue("uuid"))
	if err := s.radio.RemoveFavorite(r.Context(), username, uuid); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": true})
}

func (s *Server) handleRadioPlay(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusServiceUnavailable, "radio service unavailable")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	var req radio.PlayRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid json")
		return
	}

	var (
		st  player.State
		err error
	)
	if req.Station != nil {
		st, err = s.radio.PlayStation(r.Context(), username, *req.Station, req.QueueStations)
	} else {
		st, err = s.radio.PlayByUUID(r.Context(), username, req.StationUUID)
	}
	if errors.Is(err, radio.ErrInvalidStation) {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if errors.Is(err, radio.ErrStationNotFound) {
		writeError(w, http.StatusNotFound, err.Error())
		return
	}
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleRadioFavicon(w http.ResponseWriter, r *http.Request) {
	if s.radio == nil {
		writeError(w, http.StatusNotFound, "favicon not found")
		return
	}
	username := auth.UsernameFromContext(r.Context())
	uuid := strings.TrimSpace(r.PathValue("uuid"))
	favPath, contentType, err := s.radio.GetFaviconPath(r.Context(), username, uuid)
	if errors.Is(err, db.ErrNotFound) {
		writeError(w, http.StatusNotFound, "favicon not found")
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "public, max-age=86400")
	http.ServeFile(w, r, favPath)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
