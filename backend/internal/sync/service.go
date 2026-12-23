package sync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
)

const (
	DriftThresholdMs       = 250
	DriftConfirmHeartbeats = 2
	HeartbeatInterval      = 2 * time.Second
	DefaultLeadMs          = 700
	ClockSamples           = 5
)

var (
	ErrSyncInProgress = errors.New("sync already in progress")
	ErrPeerNotFound   = errors.New("sync peer not found")
)

// Manifest is exchanged between DropDeck instances during server-to-server sync.
type Manifest struct {
	ServerTimeMs   int64                 `json:"server_time_ms"`
	Tracks         []db.Track            `json:"tracks"`
	Tombstones     []db.SyncTombstone    `json:"tombstones"`
	Playlists      []playlist.Playlist   `json:"playlists,omitempty"`
	StarredSHA256s []string              `json:"starred_sha256s,omitempty"`
	HiddenItems    []db.HiddenItem       `json:"hidden_items,omitempty"`
	RadioFavorites []db.RadioStation     `json:"radio_favorites,omitempty"`
	TrackAnalysis  []db.TrackAnalysis    `json:"track_analysis,omitempty"`
}

// PullRequest configures a one-way pull sync from a source DropDeck server into this server.
type PullRequest struct {
	PeerID           string `json:"peer_id"`
	SourceURL        string `json:"source_url"`
	SourceToken      string `json:"source_token"`
	SourceName       string `json:"source_name"`
	IncludePlaylists *bool  `json:"include_playlists,omitempty"`
	IncludeStars     *bool  `json:"include_stars,omitempty"`
	IncludeHidden    *bool  `json:"include_hidden,omitempty"`
	IncludeRadio     *bool  `json:"include_radio,omitempty"`
	IncludeAnalysis  *bool  `json:"include_analysis,omitempty"`
	DeletionMode     string `json:"deletion_mode,omitempty"` // "hide" | "skip" | "delete"
}

// SyncJobState reports real-time progress of an active or most recent sync job.
type SyncJobState struct {
	Status           string    `json:"status"` // idle | diffing | transferring | syncing_metadata | completed | failed | cancelled
	PeerID           string    `json:"peer_id,omitempty"`
	PeerName         string    `json:"peer_name,omitempty"`
	PeerURL          string    `json:"peer_url,omitempty"`
	TotalTracks      int       `json:"total_tracks"`
	SyncedTracks     int       `json:"synced_tracks"`
	SkippedTracks    int       `json:"skipped_tracks"`
	HiddenTracks     int       `json:"hidden_tracks"`
	DeletedTracks    int       `json:"deleted_tracks"`
	TotalBytes       int64     `json:"total_bytes"`
	TransferredBytes int64     `json:"transferred_bytes"`
	CurrentTrack     string    `json:"current_track,omitempty"`
	Error            string    `json:"error,omitempty"`
	UpdatedAt        time.Time `json:"updated_at"`
}

// StateSnapshot is broadcast over WebSocket as `sync_state`.
type StateSnapshot struct {
	Job   SyncJobState  `json:"job"`
	Peers []db.SyncPeer `json:"peers"`
}

// MultiRoomPeerState tracks live alignment info for a follower peer.
type MultiRoomPeerState struct {
	PeerID        string `json:"peer_id"`
	Name          string `json:"name"`
	BaseURL       string `json:"base_url"`
	Enabled       bool   `json:"enabled"`
	ClockOffsetMs int64  `json:"clock_offset_ms"`
	LastError     string `json:"last_error,omitempty"`
	Online        bool   `json:"online"`
}

// MultiRoomSnapshot is broadcast over WebSocket as `multiroom_state`.
type MultiRoomSnapshot struct {
	Enabled bool                 `json:"enabled"`
	Peers   []MultiRoomPeerState `json:"peers"`
}

// RemoteCommand is sent from Leader to Follower via POST /api/sync/multiroom/command.
type RemoteCommand struct {
	Seq          uint64             `json:"seq,omitempty"`
	Action       string             `json:"action"` // play | pause | resume | stop | seek | mode | replace_queue | heartbeat
	TrackSHA256s []string           `json:"track_sha256s,omitempty"`
	StartIndex   int               `json:"start_index"`
	PositionMs   int64             `json:"position_ms"`
	PlayAtMs     int64             `json:"play_at_ms,omitempty"`
	LeaderTimeMs int64             `json:"leader_time_ms"`
	Status       player.Status     `json:"status,omitempty"`
	Shuffle      *bool             `json:"shuffle,omitempty"`
	Repeat       *player.RepeatMode `json:"repeat,omitempty"`
	Gapless      *bool             `json:"gapless,omitempty"`
	Optimize     *bool             `json:"optimize,omitempty"`
	EQPreset     *player.EQPreset  `json:"eq_preset,omitempty"`
}

// Service coordinates server-to-server pull sync, deletion tombstones, and multi-room playback.
type Service struct {
	store     *db.Store
	library   *library.Service
	playlists *playlist.Service
	player    *player.Manager
	httpCli   *http.Client

	onLibraryUpdated func(sha256 string)

	mu            sync.Mutex
	job           SyncJobState
	cancelSync    context.CancelFunc
	clockOffsets  map[string]int64
	peerErrors    map[string]string
	peerOnline    map[string]bool
	subs          map[chan StateSnapshot]struct{}
	mrSubs        map[chan MultiRoomSnapshot]struct{}
	executingRem  atomic.Bool
	cmdSeq        atomic.Uint64
	lastSeq       uint64
	driftStreak   int
	lastDriftSign int

	stopOnce sync.Once
	stopCh   chan struct{}
}

func NewService(
	store *db.Store,
	libSvc *library.Service,
	plSvc *playlist.Service,
	pm *player.Manager,
) *Service {
	s := &Service{
		store:        store,
		library:      libSvc,
		playlists:    plSvc,
		player:       pm,
		httpCli:      &http.Client{Timeout: 30 * time.Second},
		job:          SyncJobState{Status: "idle", UpdatedAt: time.Now().UTC()},
		clockOffsets: make(map[string]int64),
		peerErrors:   make(map[string]string),
		peerOnline:   make(map[string]bool),
		subs:         make(map[chan StateSnapshot]struct{}),
		mrSubs:       make(map[chan MultiRoomSnapshot]struct{}),
		stopCh:       make(chan struct{}),
	}
	if pm != nil {
		pm.SetOnCommand(s.HandleLeaderCommand)
	}
	go s.heartbeatLoop()
	return s
}

func (s *Service) SetOnLibraryUpdated(fn func(sha256 string)) {
	s.mu.Lock()
	s.onLibraryUpdated = fn
	s.mu.Unlock()
}

func (s *Service) Close() {
	s.stopOnce.Do(func() {
		close(s.stopCh)
	})
	s.CancelSync()
}

func (s *Service) State(ctx context.Context) StateSnapshot {
	peers, _ := s.store.ListSyncPeers(ctx)
	s.mu.Lock()
	job := s.job
	s.mu.Unlock()
	return StateSnapshot{Job: job, Peers: peers}
}

func (s *Service) MultiRoomState(ctx context.Context) MultiRoomSnapshot {
	peers, _ := s.store.ListSyncPeers(ctx)
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]MultiRoomPeerState, 0, len(peers))
	anyEnabled := false
	for _, p := range peers {
		if p.MultiRoomEnabled {
			anyEnabled = true
		}
		out = append(out, MultiRoomPeerState{
			PeerID:        p.ID,
			Name:          p.Name,
			BaseURL:       p.BaseURL,
			Enabled:       p.MultiRoomEnabled,
			ClockOffsetMs: s.clockOffsets[p.ID],
			LastError:     s.peerErrors[p.ID],
			Online:        s.peerOnline[p.ID],
		})
	}
	return MultiRoomSnapshot{Enabled: anyEnabled, Peers: out}
}

func (s *Service) Subscribe() (<-chan StateSnapshot, func()) {
	ch := make(chan StateSnapshot, 16)
	s.mu.Lock()
	s.subs[ch] = struct{}{}
	s.mu.Unlock()
	ch <- s.State(context.Background())
	return ch, func() {
		s.mu.Lock()
		if _, ok := s.subs[ch]; ok {
			delete(s.subs, ch)
			close(ch)
		}
		s.mu.Unlock()
	}
}

func (s *Service) SubscribeMultiRoom() (<-chan MultiRoomSnapshot, func()) {
	ch := make(chan MultiRoomSnapshot, 16)
	s.mu.Lock()
	s.mrSubs[ch] = struct{}{}
	s.mu.Unlock()
	ch <- s.MultiRoomState(context.Background())
	return ch, func() {
		s.mu.Lock()
		if _, ok := s.mrSubs[ch]; ok {
			delete(s.mrSubs, ch)
			close(ch)
		}
		s.mu.Unlock()
	}
}

func (s *Service) notifySync() {
	snap := s.State(context.Background())
	s.mu.Lock()
	defer s.mu.Unlock()
	for ch := range s.subs {
		select {
		case ch <- snap:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- snap:
			default:
			}
		}
	}
}

func (s *Service) notifyMultiRoom() {
	snap := s.MultiRoomState(context.Background())
	s.mu.Lock()
	defer s.mu.Unlock()
	for ch := range s.mrSubs {
		select {
		case ch <- snap:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- snap:
			default:
			}
		}
	}
}

// BuildManifest produces a snapshot of tracks, tombstones, and optional per-user sync data.
func (s *Service) BuildManifest(
	ctx context.Context,
	username string,
	includePlaylists bool,
	includeStars bool,
	includeHidden bool,
	includeRadio bool,
	includeAnalysis bool,
) (Manifest, error) {
	tracks, err := s.store.ListTracks(ctx, db.TrackFilter{Limit: 100000})
	if err != nil {
		return Manifest{}, err
	}
	tombstones, err := s.store.ListTombstones(ctx, "")
	if err != nil {
		return Manifest{}, err
	}

	m := Manifest{
		ServerTimeMs: time.Now().UnixMilli(),
		Tracks:       tracks,
		Tombstones:   tombstones,
	}

	if includePlaylists && s.playlists != nil && username != "" {
		summaries, err := s.playlists.List(ctx, username, "")
		if err == nil {
			pls := make([]playlist.Playlist, 0, len(summaries))
			for _, sum := range summaries {
				if det, err := s.playlists.Get(ctx, username, sum.ID); err == nil {
					pls = append(pls, det.Playlist)
				}
			}
			m.Playlists = pls
		}
	}
	if includeStars && username != "" {
		starred, err := s.store.ListStarredTracks(ctx, username)
		if err == nil {
			shas := make([]string, 0, len(starred))
			for _, t := range starred {
				shas = append(shas, strings.ToLower(t.SHA256))
			}
			m.StarredSHA256s = shas
		}
	}
	if includeHidden && username != "" {
		hidden, err := s.store.ListHiddenItems(ctx, username)
		if err == nil {
			m.HiddenItems = hidden
		}
	}
	if includeRadio && username != "" {
		radio, err := s.store.ListRadioFavorites(ctx, username)
		if err == nil {
			m.RadioFavorites = radio
		}
	}
	if includeAnalysis {
		analysis, err := s.store.ListAllTrackAnalysis(ctx)
		if err == nil {
			m.TrackAnalysis = analysis
		}
	}
	return m, nil
}

func boolOrDefault(ptr *bool, fallback bool) bool {
	if ptr == nil {
		return fallback
	}
	return *ptr
}

func normalizePeerID(req PullRequest) string {
	id := strings.TrimSpace(req.PeerID)
	if id != "" {
		return id
	}
	return strings.TrimRight(strings.TrimSpace(req.SourceURL), "/")
}

// StartPullSync starts an asynchronous one-way pull sync from req.SourceURL into this server.
func (s *Service) StartPullSync(username string, req PullRequest) (SyncJobState, error) {
	sourceURL := strings.TrimRight(strings.TrimSpace(req.SourceURL), "/")
	if sourceURL == "" {
		return SyncJobState{}, errors.New("source_url is required")
	}
	peerID := normalizePeerID(req)
	delMode := strings.ToLower(strings.TrimSpace(req.DeletionMode))
	if delMode != db.DeletionModeSkip && delMode != db.DeletionModeDelete {
		delMode = db.DeletionModeHide
	}
	req.SourceURL = sourceURL
	req.PeerID = peerID
	req.DeletionMode = delMode

	s.mu.Lock()
	if s.job.Status == "diffing" || s.job.Status == "transferring" || s.job.Status == "syncing_metadata" {
		s.mu.Unlock()
		return s.job, ErrSyncInProgress
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.cancelSync = cancel
	s.job = SyncJobState{
		Status:    "diffing",
		PeerID:    peerID,
		PeerName:  strings.TrimSpace(req.SourceName),
		PeerURL:   sourceURL,
		UpdatedAt: time.Now().UTC(),
	}
	jobSnap := s.job
	s.mu.Unlock()

	_, _ = s.store.UpsertSyncPeer(context.Background(), db.SyncPeer{
		ID:           peerID,
		Name:         strings.TrimSpace(req.SourceName),
		BaseURL:      sourceURL,
		AuthToken:    strings.TrimSpace(req.SourceToken),
		LastStatus:   "syncing",
		DeletionMode: delMode,
	})
	s.notifySync()

	go s.runPullSync(ctx, username, req)
	return jobSnap, nil
}

func (s *Service) CancelSync() {
	s.mu.Lock()
	cancel := s.cancelSync
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
}

func (s *Service) runPullSync(ctx context.Context, username string, req PullRequest) {
	incPlaylists := boolOrDefault(req.IncludePlaylists, true)
	incStars := boolOrDefault(req.IncludeStars, true)
	incHidden := boolOrDefault(req.IncludeHidden, true)
	incRadio := boolOrDefault(req.IncludeRadio, false)
	incAnalysis := boolOrDefault(req.IncludeAnalysis, false)

	fail := func(err error) {
		status := "failed"
		if errors.Is(err, context.Canceled) {
			status = "cancelled"
		}
		now := time.Now().UTC()
		s.mu.Lock()
		s.job.Status = status
		s.job.Error = err.Error()
		s.job.UpdatedAt = now
		s.cancelSync = nil
		synced := s.job.SyncedTracks
		total := s.job.TotalTracks
		s.mu.Unlock()

		_, _ = s.store.UpsertSyncPeer(context.Background(), db.SyncPeer{
			ID:           req.PeerID,
			Name:         req.SourceName,
			BaseURL:      req.SourceURL,
			AuthToken:    req.SourceToken,
			LastStatus:   status,
			SyncedCount:  synced,
			TotalCount:   total,
			LastError:    err.Error(),
			DeletionMode: req.DeletionMode,
		})
		s.notifySync()
	}

	manifest, err := s.fetchRemoteManifest(ctx, req, incPlaylists, incStars, incHidden, incRadio, incAnalysis)
	if err != nil {
		fail(fmt.Errorf("fetch manifest: %w", err))
		return
	}

	localTracks, err := s.store.ListTracks(ctx, db.TrackFilter{Limit: 100000})
	if err != nil {
		fail(err)
		return
	}
	localTrackMap := make(map[string]db.Track, len(localTracks))
	for _, t := range localTracks {
		localTrackMap[strings.ToLower(t.SHA256)] = t
	}

	localTombstones, err := s.store.ListTombstones(ctx, "")
	if err != nil {
		fail(err)
		return
	}
	localTombMap := make(map[string]db.SyncTombstone, len(localTombstones))
	for _, tb := range localTombstones {
		localTombMap[tombstoneKey(tb.EntityType, tb.EntityID, tb.Scope)] = tb
	}

	// Build remote track tombstone lookup (global scope "").
	remoteTrackTombs := make(map[string]db.SyncTombstone)
	for _, tb := range manifest.Tombstones {
		if tb.EntityType == db.TombstoneTrack {
			remoteTrackTombs[strings.ToLower(tb.EntityID)] = tb
		}
		_ = s.store.RecordTombstone(ctx, tb)
	}

	// Decide which remote tracks need to be downloaded.
	toDownload := make([]db.Track, 0)
	var totalBytes int64
	skipped := 0
	for _, rt := range manifest.Tracks {
		sha := strings.ToLower(rt.SHA256)
		if _, exists := localTrackMap[sha]; exists {
			// Ensure co-uploaders/claimants that exist on this server are also attributed.
			s.syncTrackUploaders(ctx, sha, rt.Uploaders)
			skipped++
			continue
		}
		// Respect local tombstone unless remote upload is strictly newer.
		if lt, deleted := localTombMap[tombstoneKey(db.TombstoneTrack, sha, "")]; deleted {
			if !rt.UploadedAt.After(lt.DeletedAt) {
				skipped++
				continue
			}
		}
		toDownload = append(toDownload, rt)
		totalBytes += rt.FileSize
	}

	s.mu.Lock()
	s.job.Status = "transferring"
	s.job.TotalTracks = len(toDownload)
	s.job.SkippedTracks = skipped
	s.job.TotalBytes = totalBytes
	s.job.UpdatedAt = time.Now().UTC()
	s.mu.Unlock()
	s.notifySync()

	// Stream missing tracks directly from source server.
	dlClient := &http.Client{Timeout: 0}
	for _, rt := range toDownload {
		if ctx.Err() != nil {
			fail(ctx.Err())
			return
		}
		sha := strings.ToLower(rt.SHA256)
		label := strings.TrimSpace(rt.Title)
		if label == "" {
			label = rt.OriginalFilename
		}
		s.mu.Lock()
		s.job.CurrentTrack = label
		s.job.UpdatedAt = time.Now().UTC()
		s.mu.Unlock()
		s.notifySync()

		if err := s.downloadAndSaveTrack(ctx, dlClient, req, rt, username); err != nil {
			fail(fmt.Errorf("download %s: %w", label, err))
			return
		}
		localTrackMap[sha] = rt

		s.mu.Lock()
		s.job.SyncedTracks++
		s.job.TransferredBytes += rt.FileSize
		s.job.UpdatedAt = time.Now().UTC()
		onLib := s.onLibraryUpdated
		s.mu.Unlock()
		if onLib != nil {
			onLib(sha)
		}
		s.notifySync()
	}

	// Apply deletion policy for remote track tombstones.
	s.mu.Lock()
	s.job.Status = "syncing_metadata"
	s.job.CurrentTrack = ""
	s.job.UpdatedAt = time.Now().UTC()
	s.mu.Unlock()
	s.notifySync()

	hiddenCount := 0
	deletedCount := 0
	for sha, tb := range remoteTrackTombs {
		lt, exists := localTrackMap[sha]
		if !exists {
			continue
		}
		if !tb.DeletedAt.After(lt.UploadedAt) {
			continue
		}
		switch req.DeletionMode {
		case db.DeletionModeHide:
			if username != "" {
				if _, err := s.store.AddHiddenItem(ctx, username, db.HiddenItem{
					Kind:     "track",
					Key:      sha,
					SHA256:   sha,
					Label:    lt.Title,
					SubLabel: lt.Artist,
				}); err == nil {
					hiddenCount++
				}
			}
		case db.DeletionModeDelete:
			if deleted, err := s.store.DeleteTracksBySHA256(ctx, []string{sha}); err == nil && len(deleted) > 0 {
				for _, dt := range deleted {
					_ = s.library.DeleteTrackFiles(dt.SHA256, dt.Ext)
				}
				if s.player != nil {
					s.player.RemoveTracksBySHA256([]string{sha})
				}
				deletedCount++
			}
		}
	}

	// Sync per-user data respecting tombstones.
	if incAnalysis {
		for _, a := range manifest.TrackAnalysis {
			if _, ok := localTrackMap[strings.ToLower(a.TrackSHA256)]; ok {
				_ = s.store.UpsertTrackAnalysis(ctx, a)
			}
		}
	}
	if incPlaylists && s.playlists != nil && username != "" {
		for _, pl := range manifest.Playlists {
			if _, deleted := localTombMap[tombstoneKey(db.TombstonePlaylist, pl.ID, username)]; deleted {
				continue
			}
			pl.Username = username
			_, _ = s.playlists.UpsertFromSync(ctx, pl)
		}
	}
	if incStars && username != "" {
		for _, sha := range manifest.StarredSHA256s {
			sha = strings.ToLower(sha)
			if _, deleted := localTombMap[tombstoneKey(db.TombstoneStar, sha, username)]; deleted {
				continue
			}
			_ = s.store.SetTrackStar(ctx, username, sha, true)
		}
	}
	if incHidden && username != "" {
		for _, hi := range manifest.HiddenItems {
			norm, err := db.NormalizeHiddenItem(hi)
			if err != nil {
				continue
			}
			if _, deleted := localTombMap[tombstoneKey(db.TombstoneHidden, norm.Kind+":"+norm.Key, username)]; deleted {
				continue
			}
			_, _ = s.store.AddHiddenItem(ctx, username, norm)
		}
	}
	if incRadio && username != "" {
		for _, rs := range manifest.RadioFavorites {
			if _, deleted := localTombMap[tombstoneKey(db.TombstoneRadioFavorite, rs.StationUUID, username)]; deleted {
				continue
			}
			_ = s.store.UpsertRadioFavorite(ctx, username, rs)
		}
	}

	// Mark peer as completed and estimate initial clock offset for multi-room readiness.
	now := time.Now().UTC()
	s.mu.Lock()
	synced := s.job.SyncedTracks
	total := s.job.TotalTracks
	s.job.Status = "completed"
	s.job.HiddenTracks = hiddenCount
	s.job.DeletedTracks = deletedCount
	s.job.CurrentTrack = ""
	s.job.Error = ""
	s.job.UpdatedAt = now
	s.cancelSync = nil
	onLib := s.onLibraryUpdated
	s.mu.Unlock()

	_, _ = s.store.UpsertSyncPeer(context.Background(), db.SyncPeer{
		ID:           req.PeerID,
		Name:         req.SourceName,
		BaseURL:      req.SourceURL,
		AuthToken:    req.SourceToken,
		LastSyncedAt: &now,
		LastStatus:   "completed",
		SyncedCount:  synced,
		TotalCount:   total,
		LastError:    "",
		DeletionMode: req.DeletionMode,
	})
	if onLib != nil {
		onLib("")
	}
	s.notifySync()
	go s.refreshClockOffset(req.PeerID, req.SourceURL, req.SourceToken)
}

func (s *Service) fetchRemoteManifest(
	ctx context.Context,
	req PullRequest,
	incPlaylists, incStars, incHidden, incRadio, incAnalysis bool,
) (Manifest, error) {
	u, err := url.Parse(req.SourceURL + "/api/sync/manifest")
	if err != nil {
		return Manifest{}, err
	}
	q := u.Query()
	q.Set("playlists", fmt.Sprintf("%t", incPlaylists))
	q.Set("stars", fmt.Sprintf("%t", incStars))
	q.Set("hidden", fmt.Sprintf("%t", incHidden))
	q.Set("radio", fmt.Sprintf("%t", incRadio))
	q.Set("analysis", fmt.Sprintf("%t", incAnalysis))
	u.RawQuery = q.Encode()

	httpReq, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return Manifest{}, err
	}
	if req.SourceToken != "" {
		httpReq.Header.Set("Authorization", "Bearer "+req.SourceToken)
	}
	resp, err := s.httpCli.Do(httpReq)
	if err != nil {
		return Manifest{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return Manifest{}, fmt.Errorf("status %d: %s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	var m Manifest
	if err := json.NewDecoder(resp.Body).Decode(&m); err != nil {
		return Manifest{}, err
	}
	return m, nil
}

func (s *Service) downloadAndSaveTrack(
	ctx context.Context,
	cli *http.Client,
	req PullRequest,
	rt db.Track,
	fallbackUser string,
) error {
	dlURL := req.SourceURL + "/api/tracks/" + strings.ToLower(rt.SHA256) + "/download"
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodGet, dlURL, nil)
	if err != nil {
		return err
	}
	if req.SourceToken != "" {
		httpReq.Header.Set("Authorization", "Bearer "+req.SourceToken)
	}
	resp, err := cli.Do(httpReq)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("status %d", resp.StatusCode)
	}

	filename := rt.OriginalFilename
	if strings.TrimSpace(filename) == "" {
		filename = rt.SHA256 + rt.Ext
	}
	uploader := fallbackUser
	if strings.TrimSpace(rt.UploadedBy) != "" {
		uploader = rt.UploadedBy
	}
	if uploader != "" {
		if _, err := s.store.GetUser(ctx, uploader); errors.Is(err, db.ErrNotFound) {
			uploader = fallbackUser
		}
	}
	_, _, err = s.library.SaveUpload(ctx, resp.Body, filename, uploader)
	if err != nil {
		return err
	}
	s.syncTrackUploaders(ctx, strings.ToLower(rt.SHA256), rt.Uploaders)
	return nil
}

func (s *Service) syncTrackUploaders(ctx context.Context, sha string, uploaders []string) {
	for _, raw := range uploaders {
		u := strings.TrimSpace(raw)
		if u == "" {
			continue
		}
		if _, err := s.store.GetUser(ctx, u); err != nil {
			continue
		}
		_, _ = s.store.AddTrackUploader(ctx, sha, u)
	}
}

func tombstoneKey(entityType, entityID, scope string) string {
	return strings.ToLower(entityType) + "|" + strings.ToLower(entityID) + "|" + strings.TrimSpace(scope)
}

// --- Multi-Room Leader & Follower ---

// EnableMultiRoomPeer upserts a peer record if baseURL is provided and sets multiroom_enabled.
func (s *Service) EnableMultiRoomPeer(ctx context.Context, id, name, baseURL, token string, enabled bool) (MultiRoomSnapshot, error) {
	id = strings.TrimSpace(id)
	baseURL = strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if id != "" && baseURL != "" {
		existing, err := s.store.GetSyncPeer(ctx, id)
		status := "completed"
		delMode := db.DeletionModeHide
		if err == nil {
			if existing.LastStatus != "" {
				status = existing.LastStatus
			}
			delMode = existing.DeletionMode
			if name == "" {
				name = existing.Name
			}
		}
		_, _ = s.store.UpsertSyncPeer(ctx, db.SyncPeer{
			ID:               id,
			Name:             name,
			BaseURL:          baseURL,
			AuthToken:        token,
			LastStatus:       status,
			MultiRoomEnabled: enabled,
			DeletionMode:     delMode,
		})
		if enabled {
			go s.refreshClockOffset(id, baseURL, token)
		}
		snap := s.MultiRoomState(ctx)
		s.notifyMultiRoom()
		return snap, nil
	}
	return s.SetMultiRoom(ctx, []string{id}, enabled)
}

func (s *Service) SetMultiRoom(ctx context.Context, peerIDs []string, enabled bool) (MultiRoomSnapshot, error) {
	if len(peerIDs) == 0 {
		return s.MultiRoomState(ctx), nil
	}
	for _, id := range peerIDs {
		if err := s.store.SetSyncPeerMultiRoom(ctx, id, enabled); err != nil {
			if errors.Is(err, db.ErrNotFound) {
				continue
			}
			return MultiRoomSnapshot{}, err
		}
		if enabled {
			if peer, err := s.store.GetSyncPeer(ctx, id); err == nil {
				go s.refreshClockOffset(peer.ID, peer.BaseURL, peer.AuthToken)
			}
		}
	}
	snap := s.MultiRoomState(ctx)
	s.notifyMultiRoom()
	return snap, nil
}

func (s *Service) refreshClockOffset(peerID, baseURL, token string) {
	var bestRTT time.Duration = -1
	var bestOffset int64
	online := false
	var lastErr string

	for i := 0; i < ClockSamples; i++ {
		t0 := time.Now()
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, strings.TrimRight(baseURL, "/")+"/api/sync/clock", nil)
		if err != nil {
			cancel()
			lastErr = err.Error()
			continue
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := s.httpCli.Do(req)
		rtt := time.Since(t0)
		if err != nil {
			cancel()
			lastErr = err.Error()
			continue
		}
		var body struct {
			ServerTimeMs int64 `json:"server_time_ms"`
		}
		err = json.NewDecoder(resp.Body).Decode(&body)
		resp.Body.Close()
		cancel()
		if err != nil || resp.StatusCode != http.StatusOK {
			lastErr = fmt.Sprintf("clock status %d", resp.StatusCode)
			continue
		}
		online = true
		lastErr = ""
		if bestRTT < 0 || rtt < bestRTT {
			bestRTT = rtt
			localMid := t0.UnixMilli() + rtt.Milliseconds()/2
			bestOffset = body.ServerTimeMs - localMid
		}
	}

	s.mu.Lock()
	s.peerOnline[peerID] = online
	s.peerErrors[peerID] = lastErr
	if online {
		s.clockOffsets[peerID] = bestOffset
	}
	s.mu.Unlock()
	s.notifyMultiRoom()
}

func (s *Service) HandleLeaderCommand(ev player.CommandEvent) {
	if s.executingRem.Load() {
		return
	}
	peers, err := s.store.ListSyncPeers(context.Background())
	if err != nil {
		return
	}
	enabled := make([]db.SyncPeer, 0)
	for _, p := range peers {
		if p.MultiRoomEnabled {
			enabled = append(enabled, p)
		}
	}
	if len(enabled) == 0 {
		return
	}

	shas := make([]string, 0, len(ev.State.Queue))
	for _, t := range ev.State.Queue {
		shas = append(shas, t.SHA256)
	}
	shuffle := ev.State.Shuffle
	repeat := ev.State.Repeat
	gapless := ev.State.Gapless
	optimize := ev.State.Optimize
	eqPreset := ev.State.EQPreset

	seq := s.cmdSeq.Add(1)
	for _, peer := range enabled {
		s.mu.Lock()
		offset := s.clockOffsets[peer.ID]
		s.mu.Unlock()

		cmd := RemoteCommand{
			Seq:          seq,
			Action:       ev.Action,
			TrackSHA256s: shas,
			StartIndex:   ev.State.QueueIndex,
			PositionMs:   ev.PositionMs,
			// Convert leader timestamp into the follower's clock domain using the estimated offset.
			LeaderTimeMs: ev.IssuedAtMs + offset,
			Status:       ev.State.Status,
			Shuffle:      &shuffle,
			Repeat:       &repeat,
			Gapless:      &gapless,
			Optimize:     &optimize,
			EQPreset:     &eqPreset,
		}
		go s.sendRemoteCommand(peer, cmd)
	}
}

func (s *Service) heartbeatLoop() {
	ticker := time.NewTicker(HeartbeatInterval)
	defer ticker.Stop()
	for {
		select {
		case <-s.stopCh:
			return
		case <-ticker.C:
			if s.player == nil || s.executingRem.Load() {
				continue
			}
			st := s.player.State()
			if st.Status != player.StatusPlaying {
				continue
			}
			peers, err := s.store.ListSyncPeers(context.Background())
			if err != nil {
				continue
			}
			shas := make([]string, 0, len(st.Queue))
			for _, t := range st.Queue {
				shas = append(shas, t.SHA256)
			}
			seq := s.cmdSeq.Add(1)
			for _, peer := range peers {
				if !peer.MultiRoomEnabled {
					continue
				}
				s.mu.Lock()
				offset := s.clockOffsets[peer.ID]
				s.mu.Unlock()

				cmd := RemoteCommand{
					Seq:          seq,
					Action:       "heartbeat",
					TrackSHA256s: shas,
					StartIndex:   st.QueueIndex,
					PositionMs:   st.PositionMs,
					LeaderTimeMs: st.ServerTimeMs + offset,
					Status:       st.Status,
				}
				if len(cmd.TrackSHA256s) == 0 && st.CurrentTrack != nil {
					cmd.TrackSHA256s = []string{st.CurrentTrack.SHA256}
				}
				go s.sendRemoteCommand(peer, cmd)
			}
		}
	}
}

func (s *Service) sendRemoteCommand(peer db.SyncPeer, cmd RemoteCommand) {
	payload, err := json.Marshal(cmd)
	if err != nil {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, strings.TrimRight(peer.BaseURL, "/")+"/api/sync/multiroom/command", bytes.NewReader(payload))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	if peer.AuthToken != "" {
		req.Header.Set("Authorization", "Bearer "+peer.AuthToken)
	}
	resp, err := s.httpCli.Do(req)
	if err != nil {
		s.mu.Lock()
		s.peerOnline[peer.ID] = false
		s.peerErrors[peer.ID] = err.Error()
		s.mu.Unlock()
		return
	}
	resp.Body.Close()
	s.mu.Lock()
	s.peerOnline[peer.ID] = resp.StatusCode == http.StatusOK
	if resp.StatusCode != http.StatusOK {
		s.peerErrors[peer.ID] = fmt.Sprintf("status %d", resp.StatusCode)
	} else {
		s.peerErrors[peer.ID] = ""
	}
	s.mu.Unlock()
}

// ApplyRemoteCommand executes a command received from a multi-room Leader server.
func (s *Service) ApplyRemoteCommand(ctx context.Context, cmd RemoteCommand) error {
	if s.player == nil {
		return nil
	}
	// Ignore stale out-of-order commands/heartbeats so a delayed heartbeat
	// can never restart playback after a newer pause or stop.
	if cmd.Seq > 0 {
		s.mu.Lock()
		if cmd.Seq < s.lastSeq {
			s.mu.Unlock()
			return nil
		}
		s.lastSeq = cmd.Seq
		s.mu.Unlock()
	}
	s.executingRem.Store(true)
	defer s.executingRem.Store(false)

	switch cmd.Action {
	case "pause":
		s.resetDrift()
		return s.player.Pause()
	case "stop":
		s.resetDrift()
		return s.player.Stop()
	case "seek":
		s.resetDrift()
		return s.player.SeekTo(cmd.PositionMs)
	case "mode":
		if err := s.player.SetMode(cmd.Shuffle, cmd.Repeat, cmd.Gapless, cmd.Optimize); err != nil {
			return err
		}
		if cmd.EQPreset != nil {
			_ = s.player.SetEQPreset(*cmd.EQPreset)
		}
		return nil
	case "play", "replace_queue", "resume":
		s.resetDrift()
		targetPos := s.compensatedPosition(cmd)
		if len(cmd.TrackSHA256s) > 0 {
			tracks, idx := s.resolveQueue(ctx, cmd.TrackSHA256s, cmd.StartIndex)
			if len(tracks) == 0 {
				return nil
			}
			// Start immediately at the leader's elapsed position (no artificial 700ms lag).
			if err := s.player.LoadQueueAt(tracks, idx, targetPos, true); err != nil {
				return err
			}
			// Compensate for any local decoder/open latency so follower catches up right away.
			if after := s.compensatedPosition(cmd); after-targetPos > 40 {
				_ = s.player.SeekTo(after)
			}
			return nil
		}
		if err := s.player.Resume(); err != nil {
			return err
		}
		if cmd.LeaderTimeMs > 0 {
			if after := s.compensatedPosition(cmd); after-cmd.PositionMs > 40 {
				_ = s.player.SeekTo(after)
			}
		}
		return nil

	case "heartbeat":
		st := s.player.State()
		if cmd.Status != player.StatusPlaying {
			s.resetDrift()
			return nil
		}
		expectedPos := s.compensatedPosition(cmd)

		// Self-heal if follower is stopped or on a different track than the leader.
		leaderSHA := ""
		if cmd.StartIndex >= 0 && cmd.StartIndex < len(cmd.TrackSHA256s) {
			leaderSHA = cmd.TrackSHA256s[cmd.StartIndex]
		} else if len(cmd.TrackSHA256s) > 0 {
			leaderSHA = cmd.TrackSHA256s[0]
		}
		if leaderSHA != "" && (st.Status != player.StatusPlaying || st.CurrentTrack == nil || !strings.EqualFold(st.CurrentTrack.SHA256, leaderSHA)) {
			s.resetDrift()
			tracks, idx := s.resolveQueue(ctx, cmd.TrackSHA256s, cmd.StartIndex)
			if len(tracks) == 0 {
				return nil
			}
			return s.player.LoadQueueAt(tracks, idx, expectedPos, true)
		}

		diff := expectedPos - st.PositionMs
		absDiff := int64(math.Abs(float64(diff)))
		if absDiff > DriftThresholdMs {
			sign := 1
			if diff < 0 {
				sign = -1
			}
			s.mu.Lock()
			if s.lastDriftSign == sign {
				s.driftStreak++
			} else {
				s.lastDriftSign = sign
				s.driftStreak = 1
			}
			shouldSeek := s.driftStreak >= DriftConfirmHeartbeats
			if shouldSeek {
				s.driftStreak = 0
			}
			s.mu.Unlock()
			if shouldSeek {
				return s.player.SeekTo(expectedPos)
			}
		} else {
			s.resetDrift()
		}
		return nil
	}
	return nil
}

func (s *Service) resetDrift() {
	s.mu.Lock()
	s.driftStreak = 0
	s.lastDriftSign = 0
	s.mu.Unlock()
}

func (s *Service) compensatedPosition(cmd RemoteCommand) int64 {
	pos := cmd.PositionMs
	if cmd.LeaderTimeMs > 0 {
		elapsed := time.Now().UnixMilli() - cmd.LeaderTimeMs
		if elapsed > 0 && elapsed < 5000 {
			pos += elapsed
		}
	}
	if pos < 0 {
		return 0
	}
	return pos
}

func (s *Service) resolveQueue(ctx context.Context, shas []string, startIndex int) ([]db.Track, int) {
	tracks := make([]db.Track, 0, len(shas))
	idx := startIndex
	for i, sha := range shas {
		tr, err := s.store.GetTrack(ctx, strings.ToLower(strings.TrimSpace(sha)))
		if err != nil {
			if i < startIndex && idx > 0 {
				idx--
			}
			continue
		}
		tracks = append(tracks, tr)
	}
	if idx < 0 || idx >= len(tracks) {
		idx = 0
	}
	return tracks, idx
}
