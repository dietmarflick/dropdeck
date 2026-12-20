package player

import (
	"sync"
	"time"
)

// NoopBackend is a headless AudioBackend for CI tests and environments without audio hardware.
type NoopBackend struct {
	mu             sync.Mutex
	playing        bool
	paused         bool
	optimize       bool
	mparams        MasteringParams
	volume         float64
	basePosMs      int64
	startedAt      time.Time
	lastPlayed     string
	nextPath       string
	nextOnAdvanced func(int64)
	seekHistory    []int64
}

func NewNoopBackend() *NoopBackend {
	return &NoopBackend{volume: 0.85}
}

func (n *NoopBackend) Play(filePath string, volume float64, onFinished func()) (int64, error) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.lastPlayed = filePath
	n.volume = volume
	n.basePosMs = 0
	n.startedAt = time.Now()
	n.playing = true
	n.paused = false
	n.nextPath = ""
	n.nextOnAdvanced = nil
	return 0, nil
}

func (n *NoopBackend) PrepareNext(filePath string, onAdvanced func(int64)) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.nextPath = filePath
	n.nextOnAdvanced = onAdvanced
	return nil
}

func (n *NoopBackend) ClearNext() {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.nextPath = ""
	n.nextOnAdvanced = nil
}

// PreparedNextPath returns the currently preloaded next file path (for tests).
func (n *NoopBackend) PreparedNextPath() string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.nextPath
}

// TriggerGaplessAdvance simulates a seamless transition to the preloaded next track (for tests).
func (n *NoopBackend) TriggerGaplessAdvance() bool {
	n.mu.Lock()
	if !n.playing || n.nextPath == "" {
		n.mu.Unlock()
		return false
	}
	n.lastPlayed = n.nextPath
	n.basePosMs = 0
	n.startedAt = time.Now()
	cb := n.nextOnAdvanced
	n.nextPath = ""
	n.nextOnAdvanced = nil
	n.mu.Unlock()
	if cb != nil {
		cb(0)
	}
	return true
}

func (n *NoopBackend) Pause() error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.playing && !n.paused {
		n.basePosMs += time.Since(n.startedAt).Milliseconds()
		n.paused = true
	}
	return nil
}

func (n *NoopBackend) Resume() error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.playing && n.paused {
		n.startedAt = time.Now()
		n.paused = false
	}
	return nil
}

func (n *NoopBackend) Stop() error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.playing = false
	n.paused = false
	n.basePosMs = 0
	n.nextPath = ""
	n.nextOnAdvanced = nil
	return nil
}

func (n *NoopBackend) SeekTo(positionMs int64) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.basePosMs = positionMs
	n.startedAt = time.Now()
	n.seekHistory = append(n.seekHistory, positionMs)
	return nil
}

func (n *NoopBackend) SetOptimize(enabled bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.optimize = enabled
}

// OptimizeEnabled returns whether playback optimization is enabled (for tests).
func (n *NoopBackend) OptimizeEnabled() bool {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.optimize
}

// SetMasteringParams stores static optimization parameters (for tests).
func (n *NoopBackend) SetMasteringParams(p MasteringParams) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.mparams = p
}

// LastMasteringParams returns the last applied MasteringParams (for tests).
func (n *NoopBackend) LastMasteringParams() MasteringParams {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.mparams
}

func (n *NoopBackend) SetVolume(volume float64) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.volume = volume
	return nil
}

func (n *NoopBackend) PositionMs() int64 {
	n.mu.Lock()
	defer n.mu.Unlock()
	if !n.playing {
		return 0
	}
	if n.paused {
		return n.basePosMs
	}
	return n.basePosMs + time.Since(n.startedAt).Milliseconds()
}

func (n *NoopBackend) Close() error {
	return n.Stop()
}
