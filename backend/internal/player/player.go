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
	QueueIndex   int        `json:"queue_index"`
	Queue        []db.Track `json:"queue"`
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
	SetMode(shuffle *bool, repeat *RepeatMode) error
	QueueAdd(tracks ...db.Track) error
	QueuePlayNext(track db.Track) error
	QueueRemove(index int) error
	QueueClear() error
	ReplaceQueueAndPlay(tracks []db.Track) error
	Close() error
}

// AudioBackend abstracts the underlying audio output (Beep/Oto hardware vs Noop).
type AudioBackend interface {
	Play(filePath string, volume float64, onFinished func()) (durationMs int64, err error)
	Pause() error
	Resume() error
	Stop() error
	SeekTo(positionMs int64) error
	SetVolume(volume float64) error
	PositionMs() int64
	Close() error
}
