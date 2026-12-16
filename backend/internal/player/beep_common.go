package player

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/flac"
	"github.com/gopxl/beep/v2/mp3"
	"github.com/gopxl/beep/v2/vorbis"
	"github.com/gopxl/beep/v2/wav"
)

// StreamOpener opens a virtual audio URI (such as cdda://<discID>/<track>) as a beep stream.
type StreamOpener func(uri string) (beep.StreamSeekCloser, beep.Format, error)

var (
	streamCfgMu       sync.RWMutex
	ffmpegBinPath     = "ffmpeg"
	cdStreamOpener    StreamOpener
	radioStreamOpener StreamOpener
)

// SetFFmpegPath configures the ffmpeg binary path used to decode .opus/.m4a files.
func SetFFmpegPath(path string) {
	streamCfgMu.Lock()
	if strings.TrimSpace(path) != "" {
		ffmpegBinPath = strings.TrimSpace(path)
	}
	streamCfgMu.Unlock()
}

// SetCDStreamOpener registers a handler for opening cdda:// Audio CD streams.
func SetCDStreamOpener(fn StreamOpener) {
	streamCfgMu.Lock()
	cdStreamOpener = fn
	streamCfgMu.Unlock()
}

// SetRadioStreamOpener registers a handler for opening radio:// Internet Radio streams.
func SetRadioStreamOpener(fn StreamOpener) {
	streamCfgMu.Lock()
	radioStreamOpener = fn
	streamCfgMu.Unlock()
}

func openAudioStream(filePath string) (beep.StreamSeekCloser, beep.Format, *os.File, error) {
	if strings.HasPrefix(filePath, "cdda://") {
		streamCfgMu.RLock()
		opener := cdStreamOpener
		streamCfgMu.RUnlock()
		if opener == nil {
			return nil, beep.Format{}, nil, fmt.Errorf("audio CD playback is not configured")
		}
		streamer, format, err := opener(filePath)
		if err != nil {
			return nil, beep.Format{}, nil, err
		}
		return streamer, format, nil, nil
	}

	if strings.HasPrefix(filePath, "radio://") {
		streamCfgMu.RLock()
		opener := radioStreamOpener
		streamCfgMu.RUnlock()
		if opener == nil {
			return nil, beep.Format{}, nil, fmt.Errorf("internet radio playback is not configured")
		}
		streamer, format, err := opener(filePath)
		if err != nil {
			return nil, beep.Format{}, nil, err
		}
		return streamer, format, nil, nil
	}

	ext := strings.ToLower(filepath.Ext(filePath))
	if ext == ".opus" || ext == ".m4a" {
		streamCfgMu.RLock()
		ffPath := ffmpegBinPath
		streamCfgMu.RUnlock()
		streamer, format, err := openFFmpegStream(filePath, ffPath)
		if err != nil {
			return nil, beep.Format{}, nil, err
		}
		return streamer, format, nil, nil
	}

	f, err := os.Open(filePath)
	if err != nil {
		return nil, beep.Format{}, nil, fmt.Errorf("open audio file: %w", err)
	}
	streamer, format, err := decodeAudio(f, ext)
	if err != nil {
		f.Close()
		return nil, beep.Format{}, nil, err
	}
	return streamer, format, f, nil
}

func decodeAudio(f *os.File, ext string) (beep.StreamSeekCloser, beep.Format, error) {
	switch strings.ToLower(ext) {
	case ".flac":
		return flac.Decode(f)
	case ".mp3":
		return mp3.Decode(f)
	case ".wav":
		return wav.Decode(f)
	case ".ogg":
		return vorbis.Decode(f)
	default:
		return nil, beep.Format{}, fmt.Errorf("unsupported format: %s", ext)
	}
}

func volumeToGain(vol float64) (gain float64, silent bool) {
	if vol <= 0.001 {
		return 0, true
	}
	if vol >= 1.0 {
		return 0, false
	}
	return math.Log2(vol) * 2.0, false
}
