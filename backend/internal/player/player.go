package player

import "github.com/dropdeck/backend/internal/db"

type Status string

const (
	StatusStopped Status = "stopped"
	StatusPlaying Status = "playing"
	StatusPaused  Status = "paused"
)

type RepeatMode string

const (
	RepeatOff RepeatMode = "off"
	RepeatOne RepeatMode = "one"
	RepeatAll RepeatMode = "all"
)

// State represents the synchronized playback state broadcast to all clients.
type State struct {
	Status       Status     `json:"status"`
	CurrentTrack *db.Track  `json:"current_track,omitempty"`
	PositionMs   int64      `json:"position_ms"`
	DurationMs   int64      `json:"duration_ms"`
	Volume       float64    `json:"volume"`
	Shuffle      bool       `json:"shuffle"`
	Repeat       RepeatMode `json:"repeat"`
	Gapless      bool       `json:"gapless"`
	Optimize     bool       `json:"optimize"`
	EQPreset     EQPreset   `json:"eq_preset"`
	EQBands      EQBands    `json:"eq_bands"`
	QueueIndex   int        `json:"queue_index"`
	Queue        []db.Track `json:"queue"`
	ServerTimeMs int64      `json:"server_time_ms"`
}

// CommandEvent describes a playback state-changing command for multi-room leader propagation.
type CommandEvent struct {
	Action     string     `json:"action"`
	PositionMs int64      `json:"position_ms"`
	State      State      `json:"state"`
	IssuedAtMs int64      `json:"issued_at_ms"`
}

// Player defines the server-side audio playback and queue control contract.
type Player interface {
	State() State
	Subscribe() (<-chan State, func())
	PlayTrack(track db.Track) error
	Pause() error
	Resume() error
	Stop() error
	Next() error
	Previous() error
	SeekTo(positionMs int64) error
	SetVolume(vol float64) error
	SetMode(shuffle *bool, repeat *RepeatMode, gapless *bool, optimize *bool) error
	QueueAdd(tracks ...db.Track) error
	QueuePlayNext(track db.Track) error
	QueueRemove(index int) error
	RemoveTracksBySHA256(shas []string)
	ReplaceTrackInQueue(oldSHA string, newTrack db.Track)
	QueueClear() error
	ReplaceQueueAndPlay(tracks []db.Track) error
	ReplaceQueueAndPlayAt(tracks []db.Track, startIndex int) error
	Close() error
}

// AudioBackend abstracts the underlying audio output (Beep/Oto hardware vs Noop).
type AudioBackend interface {
	Play(filePath string, volume float64, onFinished func()) (durationMs int64, err error)
	PrepareNext(filePath string, onAdvanced func(durationMs int64)) error
	ClearNext()
	Pause() error
	Resume() error
	Stop() error
	SeekTo(positionMs int64) error
	SetVolume(volume float64) error
	PositionMs() int64
	Close() error
}
