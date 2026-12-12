package player

import (
	"sync"
	"time"
)

// NoopBackend is a headless AudioBackend for CI tests and environments without audio hardware.
type NoopBackend struct {
	mu          sync.Mutex
	playing     bool
	paused      bool
	volume      float64
	basePosMs   int64
	startedAt   time.Time
	lastPlayed  string
	seekHistory []int64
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
	return 0, nil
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
