package library

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/dhowden/tag"
	"github.com/dropdeck/backend/internal/db"
	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/flac"
	"github.com/gopxl/beep/v2/mp3"
	"github.com/gopxl/beep/v2/vorbis"
	"github.com/gopxl/beep/v2/wav"
)

var ErrUnsupportedFormat = errors.New("unsupported audio format (supported: .flac, .mp3, .wav, .ogg)")

var supportedExts = map[string]bool{
	".flac": true,
	".mp3":  true,
	".wav":  true,
	".ogg":  true,
}

// Service manages global 1:1 audio storage, SHA-256 deduplication, and metadata extraction.
type Service struct {
	store     *db.Store
	tracksDir string
}

func NewService(store *db.Store, tracksDir string) (*Service, error) {
	if err := os.MkdirAll(tracksDir, 0o755); err != nil {
		return nil, fmt.Errorf("create tracks dir: %w", err)
	}
	return &Service{store: store, tracksDir: tracksDir}, nil
}

// TrackFilePath returns the canonical global path for a track.
func (s *Service) TrackFilePath(sha256Hex, ext string) string {
	return filepath.Join(s.tracksDir, strings.ToLower(sha256Hex)+strings.ToLower(ext))
}

// CheckAndClaim checks if a SHA-256 already exists globally; if so, claims uploader attribution.
func (s *Service) CheckAndClaim(ctx context.Context, sha256Hex, username string) (bool, db.Track, error) {
	sha256Hex = strings.ToLower(strings.TrimSpace(sha256Hex))
	_, err := s.store.GetTrack(ctx, sha256Hex)
	if errors.Is(err, db.ErrNotFound) {
		return false, db.Track{}, nil
	}
	if err != nil {
		return false, db.Track{}, err
	}
	track, err := s.store.AddTrackUploader(ctx, sha256Hex, username)
	if err != nil {
		return false, db.Track{}, err
	}
	return true, track, nil
}

// SaveUpload streams an uploaded audio file 1:1, deduplicates by SHA-256, extracts tags/duration, and indexes it.
func (s *Service) SaveUpload(ctx context.Context, r io.Reader, originalFilename, username string) (track db.Track, created bool, err error) {
	base := filepath.Base(originalFilename)
	ext := strings.ToLower(filepath.Ext(base))
	if !supportedExts[ext] {
		return db.Track{}, false, ErrUnsupportedFormat
	}

	tmp, err := os.CreateTemp(s.tracksDir, "upload-*"+ext)
	if err != nil {
		return db.Track{}, false, fmt.Errorf("create temp file: %w", err)
	}
	tmpPath := tmp.Name()
	cleanupTmp := true
	defer func() {
		tmp.Close()
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	hasher := sha256.New()
	size, err := io.Copy(io.MultiWriter(tmp, hasher), r)
	if err != nil {
		return db.Track{}, false, fmt.Errorf("read upload: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return db.Track{}, false, fmt.Errorf("close temp file: %w", err)
	}

	sum := hex.EncodeToString(hasher.Sum(nil))

	// Deduplicate if already present in index
	if existing, err := s.store.GetTrack(ctx, sum); err == nil {
		claimed, err := s.store.AddTrackUploader(ctx, existing.SHA256, username)
		if err != nil {
			return db.Track{}, false, err
		}
		return claimed, false, nil
	} else if !errors.Is(err, db.ErrNotFound) {
		return db.Track{}, false, err
	}

	destPath := s.TrackFilePath(sum, ext)
	if err := os.Rename(tmpPath, destPath); err != nil {
		return db.Track{}, false, fmt.Errorf("store track: %w", err)
	}
	cleanupTmp = false

	meta := extractMetadata(destPath, base, ext)
	newTrack := db.Track{
		SHA256:           sum,
		Ext:              ext,
		OriginalFilename: base,
		Title:            meta.Title,
		Artist:           meta.Artist,
		Album:            meta.Album,
		TrackNumber:      meta.TrackNumber,
		DurationMs:       meta.DurationMs,
		FileSize:         size,
		UploadedBy:       username,
	}

	stored, err := s.store.InsertTrack(ctx, newTrack)
	if err != nil {
		// Handle concurrent duplicate upload race cleanly by claiming attribution if another request just inserted it.
		if existing, getErr := s.store.GetTrack(ctx, sum); getErr == nil {
			claimed, claimErr := s.store.AddTrackUploader(ctx, existing.SHA256, username)
			if claimErr != nil {
				return db.Track{}, false, claimErr
			}
			return claimed, false, nil
		}
		_ = os.Remove(destPath)
		return db.Track{}, false, err
	}
	return stored, true, nil
}

type extractedMeta struct {
	Title       string
	Artist      string
	Album       string
	TrackNumber int
	DurationMs  int64
}

func extractMetadata(filePath, originalFilename, ext string) extractedMeta {
	fallbackTitle := strings.TrimSuffix(originalFilename, filepath.Ext(originalFilename))
	if fallbackTitle == "" {
		fallbackTitle = "Unknown Track"
	}

	meta := extractedMeta{
		Title:  fallbackTitle,
		Artist: "Unknown Artist",
		Album:  "Unknown Album",
	}

	if f, err := os.Open(filePath); err == nil {
		if m, err := tag.ReadFrom(f); err == nil {
			if t := strings.TrimSpace(m.Title()); t != "" {
				meta.Title = t
			}
			if a := strings.TrimSpace(m.Artist()); a != "" {
				meta.Artist = a
			}
			if al := strings.TrimSpace(m.Album()); al != "" {
				meta.Album = al
			}
			trackNum, _ := m.Track()
			meta.TrackNumber = trackNum
		}
		f.Close()
	}

	meta.DurationMs = decodeDurationMs(filePath, ext)
	return meta
}

func decodeDurationMs(filePath, ext string) int64 {
	f, err := os.Open(filePath)
	if err != nil {
		return 0
	}
	defer f.Close()

	var (
		streamer beep.StreamSeekCloser
		format   beep.Format
	)
	switch strings.ToLower(ext) {
	case ".flac":
		streamer, format, err = flac.Decode(f)
	case ".mp3":
		streamer, format, err = mp3.Decode(f)
	case ".wav":
		streamer, format, err = wav.Decode(f)
	case ".ogg":
		streamer, format, err = vorbis.Decode(f)
	default:
		return 0
	}
	if err != nil || streamer == nil {
		return 0
	}
	defer streamer.Close()

	if format.SampleRate <= 0 || streamer.Len() <= 0 {
		return 0
	}
	return format.SampleRate.D(streamer.Len()).Milliseconds()
}
