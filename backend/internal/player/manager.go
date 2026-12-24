package player

import (
	"errors"
	"math/rand"
	"strings"
	"sync"
	"time"

	"github.com/dropdeck/backend/internal/db"
)

func isRadioTrack(t db.Track) bool {
	return strings.HasPrefix(t.SHA256, "radio:")
}

var (
	ErrEmptyQueue   = errors.New("queue is empty")
	ErrInvalidIndex = errors.New("queue index out of range")
)

// TrackPathResolver resolves a Track to its local file path on disk.
type TrackPathResolver func(track db.Track) string

// Manager implements Player using a pluggable AudioBackend.
type Manager struct {
	backend     AudioBackend
	resolvePath TrackPathResolver

	mu         sync.Mutex
	status     Status
	queue      []db.Track
	queueIndex int
	volume     float64
	shuffle    bool
	repeat     RepeatMode
	gapless    bool
	optimize   bool
	eqPreset   EQPreset
	eqBands    EQBands
	durationMs int64
	playGen    uint64

	subsMu sync.Mutex
	subs   map[chan State]struct{}

	stopTicker chan struct{}
	closed     bool

	activeUser     string
	onTrackStarted func(db.Track, string)
	onCommand      func(CommandEvent)
	analysisLookup func(sha256 string) (db.TrackAnalysis, bool)
}

func NewManager(backend AudioBackend, resolvePath TrackPathResolver) *Manager {
	initialVol := 0.85
	if vr, ok := backend.(interface{ InitialVolume() (float64, bool) }); ok {
		if v, ok := vr.InitialVolume(); ok {
			initialVol = v
		}
	}
	m := &Manager{
		backend:     backend,
		resolvePath: resolvePath,
		status:      StatusStopped,
		queue:       []db.Track{},
		queueIndex:  -1,
		volume:      initialVol,
		shuffle:     false,
		repeat:      RepeatOff,
		eqPreset:    EQPresetAuto,
		subs:        make(map[chan State]struct{}),
		stopTicker:  make(chan struct{}),
	}
	go m.positionLoop()
	return m
}

func (m *Manager) SetOnTrackStarted(fn func(db.Track, string)) {
	m.mu.Lock()
	m.onTrackStarted = fn
	m.mu.Unlock()
}

// SetActiveUser records the username that last initiated playback so per-user
// play counts can be attributed even across queue auto-advance and gapless transitions.
func (m *Manager) SetActiveUser(username string) {
	m.mu.Lock()
	m.activeUser = strings.TrimSpace(username)
	m.mu.Unlock()
}

// SetOnCommand registers a listener invoked after explicit playback commands.
// Used by the multi-room leader to propagate state changes to follower servers.
func (m *Manager) SetOnCommand(fn func(CommandEvent)) {
	m.mu.Lock()
	m.onCommand = fn
	m.mu.Unlock()
}

func (m *Manager) emitCommand(action string) {
	m.mu.Lock()
	fn := m.onCommand
	if fn == nil {
		m.mu.Unlock()
		return
	}
	st := m.snapshotLocked()
	m.mu.Unlock()
	go fn(CommandEvent{
		Action:     action,
		PositionMs: st.PositionMs,
		State:      st,
		IssuedAtMs: st.ServerTimeMs,
	})
}

// SetAnalysisLookup registers an optional lookup function providing stored per-track
// whole-track optimization parameters to the audio backend.
func (m *Manager) SetAnalysisLookup(fn func(sha256 string) (db.TrackAnalysis, bool)) {
	m.mu.Lock()
	m.analysisLookup = fn
	m.mu.Unlock()
}

func (m *Manager) applyTrackAnalysisLocked(track db.Track) {
	setter, ok := m.backend.(interface{ SetMasteringParams(MasteringParams) })
	if !ok {
		return
	}
	if m.analysisLookup == nil || strings.HasPrefix(track.SHA256, "cd:") || strings.HasPrefix(track.SHA256, "radio:") {
		setter.SetMasteringParams(MasteringParams{Preset: m.eqPreset, CustomBands: m.eqBands})
		return
	}
	if a, found := m.analysisLookup(track.SHA256); found && a.Version >= AnalysisVersion {
		setter.SetMasteringParams(MasteringParams{
			HasStatic:   true,
			GainDB:      a.GainDB,
			EQLowDB:     a.EQLowDB,
			EQHighDB:    a.EQHighDB,
			Preset:      m.eqPreset,
			CustomBands: m.eqBands,
		})
		return
	}
	setter.SetMasteringParams(MasteringParams{Preset: m.eqPreset, CustomBands: m.eqBands})
}

// UpdateTrackArtist updates the Artist field of the matching active track (e.g., live ICY StreamTitle)
// and broadcasts the updated state to WebSocket subscribers.
func (m *Manager) UpdateTrackArtist(sha256, artist string) {
	artist = strings.TrimSpace(artist)
	if sha256 == "" || artist == "" {
		return
	}
	m.mu.Lock()
	changed := false
	if m.status != StatusStopped && m.queueIndex >= 0 && m.queueIndex < len(m.queue) && m.queue[m.queueIndex].SHA256 == sha256 {
		if m.queue[m.queueIndex].Artist != artist {
			m.queue[m.queueIndex].Artist = artist
			changed = true
		}
	}
	m.mu.Unlock()
	if changed {
		m.notify()
	}
}

func (m *Manager) positionLoop() {
	ticker := time.NewTicker(1 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-m.stopTicker:
			return
		case <-ticker.C:
			m.mu.Lock()
			playing := m.status == StatusPlaying
			m.mu.Unlock()
			if playing {
				m.notify()
			}
		}
	}
}

func (m *Manager) State() State {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.snapshotLocked()
}

func (m *Manager) snapshotLocked() State {
	qCopy := make([]db.Track, len(m.queue))
	copy(qCopy, m.queue)

	var current *db.Track
	var posMs int64
	durMs := m.durationMs
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) {
		t := m.queue[m.queueIndex]
		current = &t
		if m.status != StatusStopped {
			posMs = m.backend.PositionMs()
		}
		if durMs == 0 {
			durMs = t.DurationMs
		}
	}

	return State{
		Status:       m.status,
		CurrentTrack: current,
		PositionMs:   posMs,
		DurationMs:   durMs,
		Volume:       m.volume,
		Shuffle:      m.shuffle,
		Repeat:       m.repeat,
		Gapless:      m.gapless,
		Optimize:     m.optimize,
		EQPreset:     NormalizeEQPreset(m.eqPreset),
		EQBands:      m.eqBands,
		QueueIndex:   m.queueIndex,
		Queue:        qCopy,
		ServerTimeMs: time.Now().UnixMilli(),
	}
}

func (m *Manager) Subscribe() (<-chan State, func()) {
	ch := make(chan State, 16)
	m.subsMu.Lock()
	m.subs[ch] = struct{}{}
	m.subsMu.Unlock()

	ch <- m.State()

	unsub := func() {
		m.subsMu.Lock()
		if _, ok := m.subs[ch]; ok {
			delete(m.subs, ch)
			close(ch)
		}
		m.subsMu.Unlock()
	}
	return ch, unsub
}

func (m *Manager) notify() {
	st := m.State()
	m.subsMu.Lock()
	defer m.subsMu.Unlock()
	for ch := range m.subs {
		select {
		case ch <- st:
		default:
			// Drop oldest if subscriber is slow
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

func (m *Manager) PlayTrack(track db.Track) error {
	m.mu.Lock()
	// If track is already in queue, jump to it; otherwise append and play.
	idx := -1
	for i, t := range m.queue {
		if t.SHA256 == track.SHA256 {
			idx = i
			break
		}
	}
	if idx == -1 {
		m.queue = append(m.queue, track)
		idx = len(m.queue) - 1
	}
	err := m.startAtLocked(idx)
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("play")
	}
	return err
}

func (m *Manager) startAtLocked(idx int) error {
	if idx < 0 || idx >= len(m.queue) {
		return ErrInvalidIndex
	}
	m.playGen++
	gen := m.playGen
	m.queueIndex = idx
	track := m.queue[idx]
	path := m.resolvePath(track)
	m.applyTrackAnalysisLocked(track)

	durMs, err := m.backend.Play(path, m.volume, func() {
		m.onTrackFinished(gen)
	})
	if err != nil {
		m.status = StatusStopped
		return err
	}
	if durMs > 0 {
		m.durationMs = durMs
	} else {
		m.durationMs = track.DurationMs
	}
	m.status = StatusPlaying
	m.syncPreparedNextLocked()
	if m.onTrackStarted != nil {
		go m.onTrackStarted(track, m.activeUser)
	}
	return nil
}

func (m *Manager) syncPreparedNextLocked() {
	if !m.gapless || (m.status != StatusPlaying && m.status != StatusPaused) {
		m.backend.ClearNext()
		return
	}
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex]) {
		m.backend.ClearNext()
		return
	}
	nextIdx := -1
	if m.repeat == RepeatOne && m.queueIndex >= 0 && m.queueIndex < len(m.queue) {
		nextIdx = m.queueIndex
	} else {
		nextIdx = m.nextIndexLocked()
	}
	if nextIdx < 0 || nextIdx >= len(m.queue) {
		m.backend.ClearNext()
		return
	}
	gen := m.playGen
	nextTrack := m.queue[nextIdx]
	if isRadioTrack(nextTrack) {
		m.backend.ClearNext()
		return
	}
	path := m.resolvePath(nextTrack)
	if err := m.backend.PrepareNext(path, func(durMs int64) {
		m.onGaplessAdvanced(gen, nextIdx, durMs)
	}); err != nil {
		m.backend.ClearNext()
	}
}

func (m *Manager) onGaplessAdvanced(gen uint64, nextIdx int, durMs int64) {
	m.mu.Lock()
	if m.playGen != gen || m.status != StatusPlaying || nextIdx < 0 || nextIdx >= len(m.queue) {
		m.mu.Unlock()
		return
	}
	m.queueIndex = nextIdx
	m.applyTrackAnalysisLocked(m.queue[nextIdx])
	if durMs > 0 {
		m.durationMs = durMs
	} else {
		m.durationMs = m.queue[nextIdx].DurationMs
	}
	m.syncPreparedNextLocked()
	if m.onTrackStarted != nil {
		go m.onTrackStarted(m.queue[nextIdx], m.activeUser)
	}
	m.mu.Unlock()
	m.notify()
	m.emitCommand("play")
}

func (m *Manager) onTrackFinished(gen uint64) {
	m.mu.Lock()
	if m.playGen != gen || m.status != StatusPlaying {
		m.mu.Unlock()
		return
	}
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex]) {
		m.status = StatusStopped
		m.mu.Unlock()
		_ = m.backend.Stop()
		m.notify()
		m.emitCommand("stop")
		return
	}
	if m.repeat == RepeatOne && m.queueIndex >= 0 && m.queueIndex < len(m.queue) {
		_ = m.startAtLocked(m.queueIndex)
		m.mu.Unlock()
		m.notify()
		m.emitCommand("play")
		return
	}
	nextIdx := m.nextIndexLocked()
	if nextIdx == -1 {
		m.status = StatusStopped
		m.mu.Unlock()
		_ = m.backend.Stop()
		m.notify()
		m.emitCommand("stop")
		return
	}
	_ = m.startAtLocked(nextIdx)
	m.mu.Unlock()
	m.notify()
	m.emitCommand("play")
}

func (m *Manager) nextIndexLocked() int {
	if len(m.queue) == 0 {
		return -1
	}
	if m.shuffle && len(m.queue) > 1 {
		for {
			cand := rand.Intn(len(m.queue))
			if cand != m.queueIndex {
				return cand
			}
		}
	}
	if m.queueIndex+1 < len(m.queue) {
		return m.queueIndex + 1
	}
	if m.repeat == RepeatAll {
		return 0
	}
	return -1
}

func (m *Manager) Pause() error {
	m.mu.Lock()
	if m.status == StatusPlaying {
		if m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex]) {
			m.playGen++
			if err := m.backend.Stop(); err != nil {
				m.mu.Unlock()
				return err
			}
			m.status = StatusPaused
			m.mu.Unlock()
			m.notify()
			m.emitCommand("pause")
			return nil
		}
		if err := m.backend.Pause(); err != nil {
			m.mu.Unlock()
			return err
		}
		m.status = StatusPaused
	}
	m.mu.Unlock()
	m.notify()
	m.emitCommand("pause")
	return nil
}

func (m *Manager) Resume() error {
	m.mu.Lock()
	switch m.status {
	case StatusPaused:
		if m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex]) {
			if err := m.startAtLocked(m.queueIndex); err != nil {
				m.mu.Unlock()
				return err
			}
			m.mu.Unlock()
			m.notify()
			m.emitCommand("resume")
			return nil
		}
		if err := m.backend.Resume(); err != nil {
			m.mu.Unlock()
			return err
		}
		m.status = StatusPlaying
	case StatusStopped:
		if len(m.queue) == 0 {
			m.mu.Unlock()
			return ErrEmptyQueue
		}
		idx := m.queueIndex
		if idx < 0 || idx >= len(m.queue) {
			idx = 0
		}
		if err := m.startAtLocked(idx); err != nil {
			m.mu.Unlock()
			return err
		}
	}
	m.mu.Unlock()
	m.notify()
	m.emitCommand("resume")
	return nil
}

func (m *Manager) Stop() error {
	m.mu.Lock()
	m.playGen++
	err := m.backend.Stop()
	m.status = StatusStopped
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("stop")
	}
	return err
}

func (m *Manager) Next() error {
	m.mu.Lock()
	if len(m.queue) == 0 {
		m.mu.Unlock()
		return ErrEmptyQueue
	}
	nextIdx := m.nextIndexLocked()
	if nextIdx == -1 {
		m.playGen++
		_ = m.backend.Stop()
		m.status = StatusStopped
		m.mu.Unlock()
		m.notify()
		m.emitCommand("stop")
		return nil
	}
	err := m.startAtLocked(nextIdx)
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("play")
	}
	return err
}

func (m *Manager) Previous() error {
	m.mu.Lock()
	if len(m.queue) == 0 {
		m.mu.Unlock()
		return ErrEmptyQueue
	}
	// If > 3 seconds into track, restart current track (not applicable for live radio).
	isRadio := m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex])
	if !isRadio && m.status != StatusStopped && m.backend.PositionMs() > 3000 && m.queueIndex >= 0 {
		err := m.backend.SeekTo(0)
		m.mu.Unlock()
		m.notify()
		if err == nil {
			m.emitCommand("seek")
		}
		return err
	}
	prevIdx := m.queueIndex - 1
	if prevIdx < 0 {
		if m.repeat == RepeatAll {
			prevIdx = len(m.queue) - 1
		} else {
			prevIdx = 0
		}
	}
	err := m.startAtLocked(prevIdx)
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("play")
	}
	return err
}

func (m *Manager) SeekTo(positionMs int64) error {
	m.mu.Lock()
	if m.status == StatusStopped {
		m.mu.Unlock()
		return nil
	}
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) && isRadioTrack(m.queue[m.queueIndex]) {
		m.mu.Unlock()
		return nil
	}
	if positionMs < 0 {
		positionMs = 0
	}
	err := m.backend.SeekTo(positionMs)
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("seek")
	}
	return err
}

func (m *Manager) SetVolume(vol float64) error {
	if vol < 0 {
		vol = 0
	} else if vol > 1 {
		vol = 1
	}
	m.mu.Lock()
	m.volume = vol
	err := m.backend.SetVolume(vol)
	m.mu.Unlock()
	m.notify()
	return err
}

func (m *Manager) SetMode(shuffle *bool, repeat *RepeatMode, gapless *bool, optimize *bool) error {
	m.mu.Lock()
	if shuffle != nil {
		m.shuffle = *shuffle
	}
	if repeat != nil {
		switch *repeat {
		case RepeatOff, RepeatOne, RepeatAll:
			m.repeat = *repeat
		}
	}
	if gapless != nil {
		m.gapless = *gapless
	}
	if optimize != nil {
		m.optimize = *optimize
		if opt, ok := m.backend.(interface{ SetOptimize(bool) }); ok {
			opt.SetOptimize(m.optimize)
		}
	}
	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
	m.emitCommand("mode")
	return nil
}

// SetEQPreset sets the active equalizer voicing preset and applies it immediately to the active track.
func (m *Manager) SetEQPreset(preset EQPreset) error {
	m.mu.Lock()
	m.eqPreset = NormalizeEQPreset(preset)
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) {
		m.applyTrackAnalysisLocked(m.queue[m.queueIndex])
	} else if setter, ok := m.backend.(interface{ SetMasteringParams(MasteringParams) }); ok {
		setter.SetMasteringParams(MasteringParams{Preset: m.eqPreset, CustomBands: m.eqBands})
	}
	m.mu.Unlock()
	m.notify()
	return nil
}

// SetEQBands sets custom 4-band EQ gains, switches to EQPresetCustom, and applies them immediately.
func (m *Manager) SetEQBands(bands EQBands) error {
	m.mu.Lock()
	m.eqBands = ClampEQBands(bands)
	m.eqPreset = EQPresetCustom
	if m.queueIndex >= 0 && m.queueIndex < len(m.queue) {
		m.applyTrackAnalysisLocked(m.queue[m.queueIndex])
	} else if setter, ok := m.backend.(interface{ SetMasteringParams(MasteringParams) }); ok {
		setter.SetMasteringParams(MasteringParams{Preset: m.eqPreset, CustomBands: m.eqBands})
	}
	m.mu.Unlock()
	m.notify()
	return nil
}

func (m *Manager) QueueAdd(tracks ...db.Track) error {
	m.mu.Lock()
	m.queue = append(m.queue, tracks...)
	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
	m.emitCommand("mode")
	return nil
}

func (m *Manager) QueuePlayNext(track db.Track) error {
	m.mu.Lock()
	if len(m.queue) == 0 || m.queueIndex < 0 {
		m.queue = append(m.queue, track)
	} else {
		insertAt := m.queueIndex + 1
		m.queue = append(m.queue, db.Track{})
		copy(m.queue[insertAt+1:], m.queue[insertAt:])
		m.queue[insertAt] = track
	}
	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
	m.emitCommand("mode")
	return nil
}

func (m *Manager) QueueRemove(index int) error {
	m.mu.Lock()
	if index < 0 || index >= len(m.queue) {
		m.mu.Unlock()
		return ErrInvalidIndex
	}
	m.queue = append(m.queue[:index], m.queue[index+1:]...)
	if index < m.queueIndex {
		m.queueIndex--
	} else if index == m.queueIndex {
		if len(m.queue) == 0 {
			m.playGen++
			_ = m.backend.Stop()
			m.status = StatusStopped
			m.queueIndex = -1
			m.durationMs = 0
		} else {
			if m.queueIndex >= len(m.queue) {
				m.queueIndex = 0
			}
			if m.status == StatusPlaying {
				_ = m.startAtLocked(m.queueIndex)
			} else {
				m.playGen++
				_ = m.backend.Stop()
				m.status = StatusStopped
				m.durationMs = m.queue[m.queueIndex].DurationMs
			}
		}
	}
	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
	m.emitCommand("mode")
	return nil
}

// RemoveTracksBySHA256 removes any queued tracks matching shas, adjusting queueIndex
// and stopping or advancing playback if the currently playing track was removed.
func (m *Manager) RemoveTracksBySHA256(shas []string) {
	if len(shas) == 0 {
		return
	}
	target := make(map[string]struct{}, len(shas))
	for _, raw := range shas {
		sha := strings.ToLower(strings.TrimSpace(raw))
		if sha != "" {
			target[sha] = struct{}{}
		}
	}
	if len(target) == 0 {
		return
	}

	m.mu.Lock()
	if len(m.queue) == 0 {
		m.mu.Unlock()
		return
	}

	filtered := make([]db.Track, 0, len(m.queue))
	removedBeforeCurrent := 0
	currentRemoved := false
	changed := false

	for i, t := range m.queue {
		if _, match := target[strings.ToLower(t.SHA256)]; match {
			changed = true
			if i < m.queueIndex {
				removedBeforeCurrent++
			} else if i == m.queueIndex {
				currentRemoved = true
			}
			continue
		}
		filtered = append(filtered, t)
	}

	if !changed {
		m.mu.Unlock()
		return
	}

	m.queue = filtered
	if len(m.queue) == 0 {
		m.playGen++
		_ = m.backend.Stop()
		m.status = StatusStopped
		m.queueIndex = -1
		m.durationMs = 0
	} else if currentRemoved {
		m.queueIndex -= removedBeforeCurrent
		if m.queueIndex >= len(m.queue) {
			m.queueIndex = 0
		}
		if m.status == StatusPlaying {
			_ = m.startAtLocked(m.queueIndex)
		} else {
			m.playGen++
			_ = m.backend.Stop()
			m.status = StatusStopped
			m.durationMs = m.queue[m.queueIndex].DurationMs
		}
	} else if m.queueIndex >= 0 {
		m.queueIndex -= removedBeforeCurrent
	}

	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
}

// ReplaceTrackInQueue updates any queued track matching oldSHA with newTrack metadata/SHA
// in place without interrupting an active audio stream.
func (m *Manager) ReplaceTrackInQueue(oldSHA string, newTrack db.Track) {
	target := strings.ToLower(strings.TrimSpace(oldSHA))
	if target == "" {
		return
	}
	m.mu.Lock()
	changed := false
	for i := range m.queue {
		if strings.ToLower(m.queue[i].SHA256) == target {
			m.queue[i] = newTrack
			changed = true
		}
	}
	if !changed {
		m.mu.Unlock()
		return
	}
	m.syncPreparedNextLocked()
	m.mu.Unlock()
	m.notify()
}

func (m *Manager) QueueClear() error {
	m.mu.Lock()
	m.playGen++
	_ = m.backend.Stop()
	m.status = StatusStopped
	m.queue = []db.Track{}
	m.queueIndex = -1
	m.durationMs = 0
	m.mu.Unlock()
	m.notify()
	m.emitCommand("stop")
	return nil
}

func (m *Manager) ReplaceQueueAndPlay(tracks []db.Track) error {
	return m.ReplaceQueueAndPlayAt(tracks, 0)
}

func (m *Manager) LoadQueueAt(tracks []db.Track, startIndex int, positionMs int64, resume bool) error {
	m.mu.Lock()
	m.playGen++
	_ = m.backend.Stop()
	m.queue = make([]db.Track, len(tracks))
	copy(m.queue, tracks)
	if len(m.queue) == 0 {
		m.status = StatusStopped
		m.queueIndex = -1
		m.durationMs = 0
		m.mu.Unlock()
		m.notify()
		return nil
	}
	if startIndex < 0 || startIndex >= len(m.queue) {
		startIndex = 0
	}
	err := m.startAtLocked(startIndex)
	if err == nil && positionMs > 0 && !isRadioTrack(m.queue[startIndex]) {
		_ = m.backend.SeekTo(positionMs)
	}
	if err == nil && !resume {
		_ = m.backend.Pause()
		m.status = StatusPaused
	}
	m.mu.Unlock()
	m.notify()
	return err
}

func (m *Manager) ReplaceQueueAndPlayAt(tracks []db.Track, startIndex int) error {
	m.mu.Lock()
	m.playGen++
	_ = m.backend.Stop()
	m.queue = make([]db.Track, len(tracks))
	copy(m.queue, tracks)
	if len(m.queue) == 0 {
		m.status = StatusStopped
		m.queueIndex = -1
		m.durationMs = 0
		m.mu.Unlock()
		m.notify()
		return nil
	}
	if startIndex < 0 || startIndex >= len(m.queue) {
		startIndex = 0
	}
	err := m.startAtLocked(startIndex)
	m.mu.Unlock()
	m.notify()
	if err == nil {
		m.emitCommand("replace_queue")
	}
	return err
}

func (m *Manager) Close() error {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return nil
	}
	m.closed = true
	close(m.stopTicker)
	err := m.backend.Close()
	m.mu.Unlock()
	return err
}
