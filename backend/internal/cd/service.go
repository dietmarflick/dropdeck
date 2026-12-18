package cd

import (
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
	"github.com/gopxl/beep/v2"
)

const (
	settingKeyFormat  = "cd_import_format"
	settingKeyBitrate = "cd_import_bitrate"
	settingKeyTag     = "cd_import_tag"
	settingKeyDevice  = "cd_device"
)

// Service manages Audio CD detection, metadata lookup, direct playback, and library import.
type Service struct {
	store       *db.Store
	library     *library.Service
	player      player.Player
	meta        *MetadataClient
	ffmpegPath  string
	defaults    ImportSettings
	customDrive bool

	driveMu sync.Mutex
	drive   Drive

	mu           sync.Mutex
	state        CDState
	settings     ImportSettings
	releases     []ReleaseDetail
	currentTOC   *TOC
	metaGen      uint64
	importCancel context.CancelFunc
	importDone   chan struct{}
	ejecting     bool
	ejectGen     uint64
	closed       bool

	subsMu sync.Mutex
	subs   map[chan CDState]struct{}

	onTrackImported func(sha256 string)
	stopCh          chan struct{}
	pollInterval    time.Duration
}

func NewService(
	store *db.Store,
	libSvc *library.Service,
	p player.Player,
	cfg config.Config,
	drive Drive,
	meta *MetadataClient,
) *Service {
	ffPath := strings.TrimSpace(cfg.FFmpegPath)
	if ffPath == "" {
		ffPath = "ffmpeg"
	}

	defaults := ImportSettings{
		Format:      cfg.CDImportFormat,
		BitrateKbps: cfg.CDImportBitrate,
		Tag:         cfg.CDImportTag,
		Device:      cfg.CDDevice,
	}
	normalizedDefaults, err := defaults.ValidateAndNormalize(ImportSettings{
		Format:      "opus",
		BitrateKbps: 160,
		Tag:         "CD-Import",
		Device:      "auto",
	})
	if err != nil {
		normalizedDefaults = ImportSettings{
			Format:      "opus",
			BitrateKbps: 160,
			Tag:         "CD-Import",
			Device:      "auto",
		}
	}

	settings := loadPersistedSettings(context.Background(), store, normalizedDefaults)

	customDrive := drive != nil
	if !customDrive {
		drive = NewSystemDrive(settings.Device)
	}
	if meta == nil {
		meta = NewMetadataClient(cfg.CDCacheDir())
	}

	ffOK := checkFFmpegAvailable(ffPath)
	svc := &Service{
		store:        store,
		library:      libSvc,
		player:       p,
		meta:         meta,
		ffmpegPath:   ffPath,
		defaults:     normalizedDefaults,
		customDrive:  customDrive,
		drive:        drive,
		settings:     settings,
		subs:         make(map[chan CDState]struct{}),
		stopCh:       make(chan struct{}),
		pollInterval: 2 * time.Second,
		state: CDState{
			Status:          "empty",
			MetadataStatus:  "idle",
			Releases:        []ReleaseOption{},
			Tracks:          []CDTrack{},
			FFmpegAvailable: ffOK,
		},
	}

	svc.pollOnce()
	go svc.pollLoop()
	return svc
}

func loadPersistedSettings(ctx context.Context, store *db.Store, defaults ImportSettings) ImportSettings {
	out := defaults
	if store == nil {
		return out
	}
	if v, ok, err := store.GetSetting(ctx, settingKeyFormat); err == nil && ok {
		out.Format = v
	}
	if v, ok, err := store.GetSetting(ctx, settingKeyBitrate); err == nil && ok {
		if n, convErr := strconv.Atoi(v); convErr == nil {
			out.BitrateKbps = n
		}
	}
	if v, ok, err := store.GetSetting(ctx, settingKeyTag); err == nil && ok {
		out.Tag = v
	}
	if v, ok, err := store.GetSetting(ctx, settingKeyDevice); err == nil && ok {
		out.Device = v
	}
	validated, err := out.ValidateAndNormalize(defaults)
	if err != nil {
		return defaults
	}
	return validated
}

func checkFFmpegAvailable(ffmpegPath string) bool {
	if strings.TrimSpace(ffmpegPath) == "" {
		ffmpegPath = "ffmpeg"
	}
	_, err := exec.LookPath(ffmpegPath)
	return err == nil
}

func (s *Service) SetOnTrackImported(fn func(sha256 string)) {
	s.mu.Lock()
	s.onTrackImported = fn
	s.mu.Unlock()
}

func (s *Service) State() CDState {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.cloneStateLocked()
}

func (s *Service) cloneStateLocked() CDState {
	cp := s.state
	cp.Releases = append([]ReleaseOption(nil), s.state.Releases...)
	cp.Tracks = append([]CDTrack(nil), s.state.Tracks...)
	if s.state.ImportJob != nil {
		jobCopy := *s.state.ImportJob
		jobCopy.ImportedSHA256s = append([]string(nil), s.state.ImportJob.ImportedSHA256s...)
		cp.ImportJob = &jobCopy
	}
	return cp
}

func (s *Service) Subscribe() (<-chan CDState, func()) {
	ch := make(chan CDState, 16)
	s.subsMu.Lock()
	s.subs[ch] = struct{}{}
	s.subsMu.Unlock()

	ch <- s.State()

	unsub := func() {
		s.subsMu.Lock()
		if _, ok := s.subs[ch]; ok {
			delete(s.subs, ch)
			close(ch)
		}
		s.subsMu.Unlock()
	}
	return ch, unsub
}

func (s *Service) notify() {
	st := s.State()
	s.subsMu.Lock()
	defer s.subsMu.Unlock()
	for ch := range s.subs {
		select {
		case ch <- st:
		default:
			select {
			case <-ch:
			default:
			}
			select {
			case ch <- st:
			default:
			}
		}
	}
}

func (s *Service) pollLoop() {
	ticker := time.NewTicker(s.pollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-s.stopCh:
			return
		case <-ticker.C:
			s.pollOnce()
		}
	}
}

// PollNow triggers an immediate drive status check (primarily useful in tests).
func (s *Service) PollNow() {
	s.pollOnce()
}

func (s *Service) isCDPlaying() bool {
	if s.player == nil {
		return false
	}
	st := s.player.State()
	return st.Status == player.StatusPlaying &&
		st.CurrentTrack != nil &&
		strings.HasPrefix(st.CurrentTrack.SHA256, "cd:")
}

func (s *Service) pollOnce() {
	s.mu.Lock()
	if s.closed || s.ejecting || (s.state.ImportJob != nil && s.state.ImportJob.Active) {
		s.mu.Unlock()
		return
	}
	startEjectGen := s.ejectGen
	prevDiscID := s.state.DiscID
	prevPresent := s.state.DiscPresent
	prevDriveAvail := s.state.DriveAvailable
	prevDevice := s.state.Device
	prevStatus := s.state.Status
	s.mu.Unlock()

	if s.isCDPlaying() {
		return
	}

	s.driveMu.Lock()
	devPath := s.drive.DevicePath()
	drvStatus, err := s.drive.Status()
	s.driveMu.Unlock()

	if err != nil {
		errMsg := err.Error()
		if os.IsPermission(err) {
			errMsg = fmt.Sprintf("%s (ensure service user has access to %s, e.g. via cdrom group)", errMsg, devPath)
		}
		s.mu.Lock()
		if s.closed || s.ejecting || s.ejectGen != startEjectGen {
			s.mu.Unlock()
			return
		}
		changed := s.state.Error != errMsg || s.state.Status != "error" || s.state.Device != devPath
		s.state.DriveAvailable = devPath != ""
		s.state.Device = devPath
		s.state.Status = "error"
		s.state.Error = errMsg
		s.mu.Unlock()
		if changed {
			log.Printf("cd: drive %s status error: %s", devPath, errMsg)
			s.notify()
		}
		return
	}

	if drvStatus == DriveStatusNoDrive || devPath == "" {
		if !s.clearDiscIfPollFresh(startEjectGen, "no_drive", false, "", "") {
			return
		}
		if prevDriveAvail || prevPresent || prevStatus != "no_drive" || prevDevice != "" {
			if prevPresent {
				log.Printf("cd: drive %s removed", prevDevice)
			}
			s.notify()
		}
		return
	}

	if drvStatus != DriveStatusAudioDisc {
		statusStr := "empty"
		if drvStatus == DriveStatusDataDisc {
			statusStr = "empty"
		}
		if !s.clearDiscIfPollFresh(startEjectGen, statusStr, true, devPath, "") {
			return
		}
		if !prevDriveAvail || prevPresent || prevStatus != statusStr || prevDevice != devPath {
			if !prevDriveAvail {
				log.Printf("cd: optical drive detected at %s (%s)", devPath, drvStatus)
			} else if prevPresent {
				log.Printf("cd: disc removed from %s", devPath)
			}
			s.notify()
		}
		return
	}

	s.driveMu.Lock()
	toc, err := s.drive.ReadTOC()
	s.driveMu.Unlock()
	if err != nil {
		errMsg := fmt.Sprintf("read TOC failed: %v", err)
		s.mu.Lock()
		if s.closed || s.ejecting || s.ejectGen != startEjectGen {
			s.mu.Unlock()
			return
		}
		changed := s.state.Error != errMsg || s.state.Status != "error"
		s.state.DriveAvailable = true
		s.state.Device = devPath
		s.state.Status = "error"
		s.state.Error = errMsg
		s.mu.Unlock()
		if changed {
			log.Printf("cd: %s (%s)", errMsg, devPath)
			s.notify()
		}
		return
	}
	discID, err := ComputeDiscID(toc)
	if err != nil {
		errMsg := fmt.Sprintf("compute disc ID failed: %v", err)
		s.mu.Lock()
		if s.closed || s.ejecting || s.ejectGen != startEjectGen {
			s.mu.Unlock()
			return
		}
		changed := s.state.Error != errMsg || s.state.Status != "error"
		s.state.DriveAvailable = true
		s.state.Device = devPath
		s.state.Status = "error"
		s.state.Error = errMsg
		s.mu.Unlock()
		if changed {
			log.Printf("cd: %s (%s)", errMsg, devPath)
			s.notify()
		}
		return
	}

	if prevPresent && prevDiscID == discID && prevDriveAvail && prevDevice == devPath {
		return
	}

	audioTracks := toc.AudioTracks()
	log.Printf("cd: audio CD detected on %s (disc_id=%s, tracks=%d)", devPath, discID, len(audioTracks))
	cdTracks := make([]CDTrack, 0, len(audioTracks))
	for _, tr := range audioTracks {
		sectors := tr.EndLBA - tr.StartLBA
		if sectors < 0 {
			sectors = 0
		}
		durMs := int64(sectors) * 1000 / SectorsPerSecond
		cdTracks = append(cdTracks, CDTrack{
			Number:     tr.Number,
			Title:      fmt.Sprintf("Track %d", tr.Number),
			Artist:     "",
			DurationMs: durMs,
			StartLBA:   tr.StartLBA,
			EndLBA:     tr.EndLBA,
		})
	}

	tocCopy := toc
	s.mu.Lock()
	if s.closed || s.ejecting || s.ejectGen != startEjectGen {
		s.mu.Unlock()
		return
	}
	s.releases = nil
	s.currentTOC = &tocCopy
	s.metaGen++
	gen := s.metaGen
	s.state = CDState{
		DriveAvailable:  true,
		Device:          devPath,
		DiscPresent:     true,
		DiscID:          discID,
		Status:          "ready",
		MetadataStatus:  "loading",
		Releases:        []ReleaseOption{},
		Tracks:          cdTracks,
		FFmpegAvailable: checkFFmpegAvailable(s.ffmpegPath),
	}
	s.mu.Unlock()
	s.notify()

	go s.fetchMetadataAsync(discID, len(cdTracks), &tocCopy, false, gen)
}

func (s *Service) clearDiscLocked(status string, driveAvail bool, device, errMsg string) (bool, context.CancelFunc) {
	hadDisc := s.state.DiscPresent
	cancel := s.importCancel
	s.releases = nil
	s.currentTOC = nil
	s.metaGen++
	s.state = CDState{
		DriveAvailable:  driveAvail,
		Device:          device,
		DiscPresent:     false,
		Status:          status,
		MetadataStatus:  "idle",
		Releases:        []ReleaseOption{},
		Tracks:          []CDTrack{},
		FFmpegAvailable: checkFFmpegAvailable(s.ffmpegPath),
		Error:           errMsg,
	}
	return hadDisc, cancel
}

func (s *Service) clearDiscIfPollFresh(startEjectGen uint64, status string, driveAvail bool, device, errMsg string) bool {
	s.mu.Lock()
	if s.closed || s.ejecting || s.ejectGen != startEjectGen {
		s.mu.Unlock()
		return false
	}
	hadDisc, cancel := s.clearDiscLocked(status, driveAvail, device, errMsg)
	s.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if hadDisc {
		s.stopCDPlaybackIfActive()
	}
	return true
}

func (s *Service) clearDisc(status string, driveAvail bool, device, errMsg string) {
	s.mu.Lock()
	hadDisc, cancel := s.clearDiscLocked(status, driveAvail, device, errMsg)
	s.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if hadDisc {
		s.stopCDPlaybackIfActive()
	}
}

func (s *Service) stopCDPlaybackIfActive() {
	if s.player == nil {
		return
	}
	st := s.player.State()
	if st.CurrentTrack != nil && strings.HasPrefix(st.CurrentTrack.SHA256, "cd:") {
		_ = s.player.Stop()
	}
}

func (s *Service) resetMetadataLocked() {
	s.releases = nil
	s.state.Releases = []ReleaseOption{}
	s.state.SelectedReleaseID = ""
	s.state.Album = ""
	s.state.Artist = ""
	s.state.Year = ""
	s.state.HasCover = false
	s.state.MetadataStatus = "not_found"
	for i := range s.state.Tracks {
		s.state.Tracks[i].Title = fmt.Sprintf("Track %d", s.state.Tracks[i].Number)
		s.state.Tracks[i].Artist = ""
	}
}

// ResetMetadata clears fetched release/cover metadata and restores default Track <N> names.
func (s *Service) ResetMetadata() (CDState, error) {
	s.mu.Lock()
	if s.state.ImportJob != nil && s.state.ImportJob.Active {
		s.mu.Unlock()
		return s.State(), ErrImportInProgress
	}
	if !s.state.DiscPresent || s.state.DiscID == "" {
		s.mu.Unlock()
		return s.State(), ErrNoDisc
	}
	discID := s.state.DiscID
	s.metaGen++
	s.resetMetadataLocked()
	s.mu.Unlock()

	s.meta.ClearMetadataCache(discID)
	s.notify()
	return s.State(), nil
}

func (s *Service) fetchMetadataAsync(discID string, trackCount int, toc *TOC, forceRefresh bool, gen uint64) {
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()

	res, err := s.meta.LookupDiscWithTOC(ctx, discID, trackCount, toc, forceRefresh)
	if err != nil {
		notFound := errors.Is(err, ErrDiscNotFound)
		status := "error"
		if notFound {
			status = "not_found"
		}
		log.Printf("cd: metadata lookup for %s finished (%s): %v", discID, status, err)
		s.mu.Lock()
		if s.state.DiscID != discID || s.metaGen != gen {
			s.mu.Unlock()
			return
		}
		if notFound {
			s.resetMetadataLocked()
		} else {
			s.state.MetadataStatus = status
		}
		s.mu.Unlock()
		if notFound {
			s.meta.ClearMetadataCache(discID)
		}
		s.notify()
		return
	}

	relOpts := make([]ReleaseOption, 0, len(res.Releases))
	releaseIDs := make([]string, 0, len(res.Releases))
	for _, r := range res.Releases {
		relOpts = append(relOpts, ReleaseOption{
			ID:      r.ID,
			Title:   r.Title,
			Artist:  r.Artist,
			Date:    r.Date,
			Country: r.Country,
		})
		if r.ID != "" {
			releaseIDs = append(releaseIDs, r.ID)
		}
	}

	selected := res.Releases[0]
	_, _, hasCover := s.meta.CachedCover(discID)
	if forceRefresh {
		hasCover = false
	}

	log.Printf("cd: metadata found for %s: %s - %s (%d release(s))", discID, selected.Artist, selected.Title, len(res.Releases))
	s.mu.Lock()
	if s.state.DiscID != discID || s.metaGen != gen {
		s.mu.Unlock()
		return
	}
	s.releases = res.Releases
	s.state.Releases = relOpts
	s.applyReleaseLocked(selected, hasCover)
	s.state.MetadataStatus = "found"
	s.mu.Unlock()
	s.notify()

	if !hasCover && len(releaseIDs) > 0 {
		go s.fetchCoverAsync(discID, releaseIDs, forceRefresh, gen)
	}
}

func (s *Service) fetchCoverAsync(discID string, releaseIDs []string, forceRefresh bool, gen uint64) {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()

	maxTries := len(releaseIDs)
	if maxTries > 3 {
		maxTries = 3
	}
	for i := 0; i < maxTries; i++ {
		s.mu.Lock()
		stale := s.state.DiscID != discID || s.metaGen != gen
		s.mu.Unlock()
		if stale {
			return
		}
		if _, _, err := s.meta.FetchCover(ctx, discID, releaseIDs[i], forceRefresh && i == 0); err == nil {
			s.mu.Lock()
			match := s.state.DiscID == discID && s.metaGen == gen
			if match {
				s.state.HasCover = true
			}
			s.mu.Unlock()
			if !match {
				s.meta.ClearCoverCache(discID)
				return
			}
			s.notify()
			return
		}
	}
}

func (s *Service) applyReleaseLocked(rel ReleaseDetail, hasCover bool) {
	s.state.SelectedReleaseID = rel.ID
	s.state.Album = rel.Title
	s.state.Artist = rel.Artist
	s.state.Year = rel.Date
	s.state.HasCover = hasCover

	byNum := make(map[int]TrackMeta, len(rel.Tracks))
	for _, tm := range rel.Tracks {
		byNum[tm.Number] = tm
	}
	for i := range s.state.Tracks {
		num := s.state.Tracks[i].Number
		if tm, ok := byNum[num]; ok {
			s.state.Tracks[i].Title = tm.Title
			s.state.Tracks[i].Artist = tm.Artist
		}
	}
}

func (s *Service) RefreshLookup(ctx context.Context, releaseID string) (CDState, error) {
	s.mu.Lock()
	if !s.state.DiscPresent || s.state.DiscID == "" {
		s.mu.Unlock()
		return s.State(), ErrNoDisc
	}
	discID := s.state.DiscID
	trackCount := len(s.state.Tracks)
	toc := s.currentTOC
	var chosen *ReleaseDetail
	if releaseID != "" {
		for i := range s.releases {
			if s.releases[i].ID == releaseID {
				cp := s.releases[i]
				chosen = &cp
				break
			}
		}
	}
	s.mu.Unlock()

	if chosen != nil {
		s.mu.Lock()
		s.metaGen++
		gen := s.metaGen
		s.mu.Unlock()
		_, _, coverErr := s.meta.FetchCover(ctx, discID, chosen.ID, true)
		s.mu.Lock()
		if s.state.DiscID == discID && s.metaGen == gen {
			s.applyReleaseLocked(*chosen, coverErr == nil)
			s.state.MetadataStatus = "found"
		}
		s.mu.Unlock()
		s.notify()
		return s.State(), nil
	}

	s.mu.Lock()
	s.metaGen++
	gen := s.metaGen
	s.state.MetadataStatus = "loading"
	s.mu.Unlock()
	s.notify()

	s.fetchMetadataAsync(discID, trackCount, toc, true, gen)
	return s.State(), nil
}

func (s *Service) GetCoverPath(discID string) (string, string, error) {
	if strings.TrimSpace(discID) == "" {
		discID = s.State().DiscID
	}
	if p, mime, ok := s.meta.CachedCover(discID); ok {
		return p, mime, nil
	}
	return "", "", db.ErrNotFound
}

func (s *Service) OpenTrackStream(uri string) (beep.StreamSeekCloser, beep.Format, error) {
	// URI format: cdda://<discID>:<trackNumber> (from "cd:<discID>:<trackNumber>")
	trimmed := strings.TrimPrefix(uri, "cdda://")
	parts := strings.Split(trimmed, ":")
	if len(parts) != 2 {
		return nil, beep.Format{}, fmt.Errorf("invalid CD URI %q", uri)
	}
	discID := parts[0]
	trackNum, err := strconv.Atoi(parts[1])
	if err != nil {
		return nil, beep.Format{}, fmt.Errorf("invalid CD track number in %q", uri)
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.state.ImportJob != nil && s.state.ImportJob.Active {
		return nil, beep.Format{}, ErrImportInProgress
	}
	if !s.state.DiscPresent || s.state.DiscID != discID {
		return nil, beep.Format{}, ErrNoDisc
	}
	for _, tr := range s.state.Tracks {
		if tr.Number == trackNum {
			streamer, format := NewCDDAStreamer(s.drive, &s.driveMu, tr.StartLBA, tr.EndLBA)
			return streamer, format, nil
		}
	}
	return nil, beep.Format{}, fmt.Errorf("track %d not found on disc", trackNum)
}

func (s *Service) PlayTrack(trackNumber int) (player.State, error) {
	if s.player == nil {
		return player.State{}, fmt.Errorf("player not configured")
	}

	s.mu.Lock()
	if s.state.ImportJob != nil && s.state.ImportJob.Active {
		s.mu.Unlock()
		return player.State{}, ErrImportInProgress
	}
	if !s.state.DiscPresent || len(s.state.Tracks) == 0 {
		s.mu.Unlock()
		return player.State{}, ErrNoDisc
	}
	discID := s.state.DiscID
	album := s.state.Album
	if album == "" {
		album = "Audio CD"
	}
	albumArtist := s.state.Artist
	if albumArtist == "" {
		albumArtist = "Unknown Artist"
	}

	queue := make([]db.Track, 0, len(s.state.Tracks))
	startIdx := 0
	for i, tr := range s.state.Tracks {
		if tr.Number == trackNumber {
			startIdx = i
		}
		trArtist := tr.Artist
		if trArtist == "" {
			trArtist = albumArtist
		}
		queue = append(queue, db.Track{
			SHA256:      fmt.Sprintf("cd:%s:%02d", discID, tr.Number),
			Ext:         ".cdda",
			Title:       tr.Title,
			Artist:      trArtist,
			Album:       album,
			AlbumArtist: albumArtist,
			TrackNumber: tr.Number,
			DurationMs:  tr.DurationMs,
		})
	}
	s.mu.Unlock()

	if err := s.player.ReplaceQueueAndPlayAt(queue, startIdx); err != nil {
		return player.State{}, err
	}
	return s.player.State(), nil
}

func (s *Service) StartImport(req ImportRequest, username string) (CDState, error) {
	s.mu.Lock()
	if s.state.ImportJob != nil && s.state.ImportJob.Active {
		s.mu.Unlock()
		return s.State(), ErrImportInProgress
	}
	if !s.state.DiscPresent || len(s.state.Tracks) == 0 {
		s.mu.Unlock()
		return s.State(), ErrNoDisc
	}
	if !checkFFmpegAvailable(s.ffmpegPath) {
		s.state.FFmpegAvailable = false
		s.mu.Unlock()
		return s.State(), ErrFFmpegMissing
	}

	if req.ReleaseID != "" && req.ReleaseID != s.state.SelectedReleaseID {
		for _, r := range s.releases {
			if r.ID == req.ReleaseID {
				s.applyReleaseLocked(r, s.state.HasCover)
				break
			}
		}
	}

	selectedTracks, err := filterAndOrderTracks(s.state.Tracks, req.TrackNumbers)
	if err != nil {
		s.mu.Unlock()
		return s.State(), err
	}
	if len(selectedTracks) == 0 {
		s.mu.Unlock()
		return s.State(), fmt.Errorf("no tracks selected")
	}

	settings := s.settings
	snapshot := s.cloneStateLocked()
	jobCtx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	s.importCancel = cancel
	s.importDone = done
	s.state.ImportJob = &ImportJobState{
		Active:      true,
		DiscID:      snapshot.DiscID,
		TotalTracks: len(selectedTracks),
		Phase:       "starting",
	}
	s.mu.Unlock()

	// Stop direct CD playback so it does not compete with importing from the drive.
	s.stopCDPlaybackIfActive()

	var coverPath, coverMime string
	var coverBytes []byte
	if p, mime, ok := s.meta.CachedCover(snapshot.DiscID); ok {
		if b, err := os.ReadFile(p); err == nil && len(b) > 0 {
			coverPath = p
			coverMime = mime
			coverBytes = b
		}
	}

	s.notify()
	go s.runImportJob(jobCtx, done, req, username, settings, snapshot, selectedTracks, coverPath, coverMime, coverBytes)
	return s.State(), nil
}

func (s *Service) CancelImport() CDState {
	s.mu.Lock()
	cancel := s.importCancel
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	return s.State()
}

func (s *Service) updateImportProgress(job ImportJobState) {
	s.mu.Lock()
	s.state.ImportJob = &job
	s.mu.Unlock()
	s.notify()
}

func (s *Service) markTrackImported(discID string, trackNum int, sha string) {
	s.mu.Lock()
	if s.state.DiscID == discID {
		for i := range s.state.Tracks {
			if s.state.Tracks[i].Number == trackNum {
				s.state.Tracks[i].Imported = true
				s.state.Tracks[i].ImportedSHA256 = sha
				break
			}
		}
	}
	s.mu.Unlock()
}

func (s *Service) finishImportJob(errMsg string, importedSHAs []string) {
	s.mu.Lock()
	total := 0
	if s.state.ImportJob != nil {
		total = s.state.ImportJob.TotalTracks
	}
	s.state.ImportJob = &ImportJobState{
		Active:          false,
		DiscID:          s.state.DiscID,
		TotalTracks:     total,
		CompletedTracks: len(importedSHAs),
		Phase:           "done",
		TrackProgress:   1,
		OverallProgress: 1,
		Error:           errMsg,
		ImportedSHA256s: append([]string(nil), importedSHAs...),
	}
	if errMsg != "" {
		s.state.ImportJob.Phase = "error"
	}
	s.mu.Unlock()
	s.notify()
}

func (s *Service) Eject() error {
	s.mu.Lock()
	if s.ejecting {
		s.mu.Unlock()
		return fmt.Errorf("eject already in progress")
	}
	s.ejecting = true
	s.ejectGen++
	cancel := s.importCancel
	done := s.importDone
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		s.ejecting = false
		s.mu.Unlock()
	}()

	if cancel != nil {
		cancel()
	}
	if done != nil {
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}
	s.stopCDPlaybackIfActive()

	s.driveMu.Lock()
	err := s.drive.Eject()
	devPath := s.drive.DevicePath()
	s.driveMu.Unlock()
	if err != nil {
		log.Printf("cd: eject %s failed: %v", devPath, err)
		return err
	}

	log.Printf("cd: ejected disc from %s", devPath)
	s.clearDisc("empty", devPath != "", devPath, "")
	s.notify()
	return nil
}

func (s *Service) Settings() (ImportSettings, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.settings, checkFFmpegAvailable(s.ffmpegPath)
}

func (s *Service) UpdateSettings(ctx context.Context, next ImportSettings) (ImportSettings, error) {
	validated, err := next.ValidateAndNormalize(s.defaults)
	if err != nil {
		return ImportSettings{}, err
	}

	if s.store != nil {
		if err := s.store.SetSetting(ctx, settingKeyFormat, validated.Format); err != nil {
			return ImportSettings{}, err
		}
		if err := s.store.SetSetting(ctx, settingKeyBitrate, strconv.Itoa(validated.BitrateKbps)); err != nil {
			return ImportSettings{}, err
		}
		if err := s.store.SetSetting(ctx, settingKeyTag, validated.Tag); err != nil {
			return ImportSettings{}, err
		}
		if err := s.store.SetSetting(ctx, settingKeyDevice, validated.Device); err != nil {
			return ImportSettings{}, err
		}
	}

	s.mu.Lock()
	deviceChanged := s.settings.Device != validated.Device
	s.settings = validated
	custom := s.customDrive
	s.mu.Unlock()

	if deviceChanged && !custom {
		s.driveMu.Lock()
		s.drive = NewSystemDrive(validated.Device)
		s.driveMu.Unlock()
		s.pollOnce()
	}
	return validated, nil
}

func (s *Service) Close() error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return nil
	}
	s.closed = true
	cancel := s.importCancel
	close(s.stopCh)
	s.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	return nil
}
