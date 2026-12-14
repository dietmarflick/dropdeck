package cd

import (
	"errors"
	"fmt"
	"strings"
)

const (
	SectorSize       = 2352
	SectorsPerSecond = 75
	SamplesPerSector = 588
	CDDASampleRate   = 44100
)

var (
	ErrNoDisc           = errors.New("no audio CD inserted")
	ErrNoDrive          = errors.New("no CD drive available")
	ErrDiscNotFound     = errors.New("disc metadata not found online")
	ErrImportInProgress = errors.New("CD import is already in progress")
	ErrFFmpegMissing    = errors.New("ffmpeg is not available on the server")
)

type DriveStatus string

const (
	DriveStatusNoDrive   DriveStatus = "no_drive"
	DriveStatusEmpty     DriveStatus = "empty"
	DriveStatusTrayOpen  DriveStatus = "tray_open"
	DriveStatusNotReady  DriveStatus = "not_ready"
	DriveStatusAudioDisc DriveStatus = "audio_disc"
	DriveStatusDataDisc  DriveStatus = "data_disc"
)

type TOCTrack struct {
	Number   int
	StartLBA int
	EndLBA   int
	IsAudio  bool
}

type TOC struct {
	FirstTrack int
	LastTrack  int
	LeadoutLBA int
	Tracks     []TOCTrack
}

// AudioTracks returns only the audio tracks in ascending track order.
func (t TOC) AudioTracks() []TOCTrack {
	out := make([]TOCTrack, 0, len(t.Tracks))
	for _, tr := range t.Tracks {
		if tr.IsAudio {
			out = append(out, tr)
		}
	}
	return out
}

// Drive abstracts physical or mocked optical CD-ROM access.
type Drive interface {
	DevicePath() string
	Status() (DriveStatus, error)
	ReadTOC() (TOC, error)
	ReadSectors(startLBA int, count int, buf []byte) (int, error)
	Eject() error
}

type ReleaseOption struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
	Date    string `json:"date"`
	Country string `json:"country"`
}

type CDTrack struct {
	Number         int    `json:"number"`
	Title          string `json:"title"`
	Artist         string `json:"artist"`
	DurationMs     int64  `json:"duration_ms"`
	StartLBA       int    `json:"start_lba"`
	EndLBA         int    `json:"end_lba"`
	Imported       bool   `json:"imported"`
	ImportedSHA256 string `json:"imported_sha256,omitempty"`
}

type ImportJobState struct {
	Active          bool     `json:"active"`
	DiscID          string   `json:"disc_id,omitempty"`
	TotalTracks     int      `json:"total_tracks"`
	CompletedTracks int      `json:"completed_tracks"`
	CurrentTrack    int      `json:"current_track"`
	CurrentTitle    string   `json:"current_title"`
	Phase           string   `json:"phase"`
	TrackProgress   float64  `json:"track_progress"`
	OverallProgress float64  `json:"overall_progress"`
	Error           string   `json:"error,omitempty"`
	ImportedSHA256s []string `json:"imported_sha256s,omitempty"`
}

type CDState struct {
	DriveAvailable    bool            `json:"drive_available"`
	Device            string          `json:"device"`
	DiscPresent       bool            `json:"disc_present"`
	DiscID            string          `json:"disc_id"`
	Status            string          `json:"status"`
	MetadataStatus    string          `json:"metadata_status"`
	Artist            string          `json:"artist"`
	Album             string          `json:"album"`
	Year              string          `json:"year"`
	SelectedReleaseID string          `json:"selected_release_id"`
	HasCover          bool            `json:"has_cover"`
	Releases          []ReleaseOption `json:"releases"`
	Tracks            []CDTrack       `json:"tracks"`
	FFmpegAvailable   bool            `json:"ffmpeg_available"`
	ImportJob         *ImportJobState `json:"import_job,omitempty"`
	Error             string          `json:"error,omitempty"`
}

type ImportSettings struct {
	Format      string `json:"format"`
	BitrateKbps int    `json:"bitrate_kbps"`
	Tag         string `json:"tag"`
	Device      string `json:"device"`
}

// ValidateAndNormalize validates CD import settings and applies defaults for omitted fields.
func (s ImportSettings) ValidateAndNormalize(defaults ImportSettings) (ImportSettings, error) {
	out := s
	out.Format = strings.ToLower(strings.TrimSpace(out.Format))
	if out.Format == "" {
		out.Format = strings.ToLower(strings.TrimSpace(defaults.Format))
	}
	if out.Format == "" {
		out.Format = "opus"
	}
	switch out.Format {
	case "opus", "ogg", "mp3", "m4a":
	default:
		return ImportSettings{}, fmt.Errorf("unsupported import format %q (supported: opus, ogg, mp3, m4a)", out.Format)
	}

	if out.BitrateKbps <= 0 {
		out.BitrateKbps = defaults.BitrateKbps
	}
	if out.BitrateKbps <= 0 {
		out.BitrateKbps = 160
	}
	if out.BitrateKbps < 64 || out.BitrateKbps > 320 {
		return ImportSettings{}, fmt.Errorf("bitrate_kbps must be between 64 and 320")
	}

	out.Tag = strings.TrimSpace(out.Tag)
	out.Device = strings.TrimSpace(out.Device)
	if out.Device == "" {
		out.Device = defaults.Device
	}
	if out.Device == "" {
		out.Device = "auto"
	}
	return out, nil
}

type ImportRequest struct {
	TrackNumbers []int          `json:"track_numbers"`
	Artist       string         `json:"artist"`
	Album        string         `json:"album"`
	Year         string         `json:"year"`
	Tag          *string        `json:"tag"`
	ReleaseID    string         `json:"release_id"`
	TrackTitles  map[int]string `json:"track_titles"`
}
