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
	coversDir string
}

func NewService(store *db.Store, tracksDir, coversDir string) (*Service, error) {
	if err := os.MkdirAll(tracksDir, 0o755); err != nil {
		return nil, fmt.Errorf("create tracks dir: %w", err)
	}
	if coversDir != "" {
		if err := os.MkdirAll(coversDir, 0o755); err != nil {
			return nil, fmt.Errorf("create covers dir: %w", err)
		}
	}
	return &Service{store: store, tracksDir: tracksDir, coversDir: coversDir}, nil
}

// TrackFilePath returns the canonical global path for a track.
func (s *Service) TrackFilePath(sha256Hex, ext string) string {
	return filepath.Join(s.tracksDir, strings.ToLower(sha256Hex)+strings.ToLower(ext))
}

// DeleteTrackFiles removes a track's audio file and any cached cover art from disk.
func (s *Service) DeleteTrackFiles(sha256Hex, ext string) error {
	sha := strings.ToLower(strings.TrimSpace(sha256Hex))
	if sha == "" {
		return nil
	}
	audioPath := s.TrackFilePath(sha, ext)
	if err := os.Remove(audioPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove track %s: %w", audioPath, err)
	}
	if s.coversDir != "" {
		for _, coverExt := range []string{".jpg", ".png", ".webp", ".none"} {
			p := filepath.Join(s.coversDir, sha+coverExt)
			_ = os.Remove(p)
		}
	}
	return nil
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
	s.cacheCoverFromFile(sum, destPath)
	newTrack := db.Track{
		SHA256:           sum,
		Ext:              ext,
		OriginalFilename: base,
		Title:            meta.Title,
		Artist:           meta.Artist,
		Album:            meta.Album,
		AlbumArtist:      meta.AlbumArtist,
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
	AlbumArtist string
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
			if aa := strings.TrimSpace(m.AlbumArtist()); aa != "" {
				meta.AlbumArtist = aa
			}
			trackNum, _ := m.Track()
			meta.TrackNumber = trackNum
		}
		f.Close()
	}

	meta.DurationMs = decodeDurationMs(filePath, ext)
	return meta
}

// GetCoverPath returns the cached cover image path and MIME content type for a track.
// If not yet cached, it lazily extracts embedded cover art from the stored track file.
func (s *Service) GetCoverPath(ctx context.Context, sha256Hex string) (string, string, error) {
	sha256Hex = strings.ToLower(strings.TrimSpace(sha256Hex))
	if s.coversDir == "" {
		return "", "", db.ErrNotFound
	}

	if path, mime, ok := s.findCachedCover(sha256Hex); ok {
		return path, mime, nil
	}
	if _, err := os.Stat(filepath.Join(s.coversDir, sha256Hex+".none")); err == nil {
		return "", "", db.ErrNotFound
	}

	track, err := s.store.GetTrack(ctx, sha256Hex)
	if err != nil {
		return "", "", err
	}
	s.cacheCoverFromFile(sha256Hex, s.TrackFilePath(track.SHA256, track.Ext))

	if path, mime, ok := s.findCachedCover(sha256Hex); ok {
		return path, mime, nil
	}
	return "", "", db.ErrNotFound
}

func (s *Service) findCachedCover(sha256Hex string) (string, string, bool) {
	candidates := []struct {
		ext  string
		mime string
	}{
		{".jpg", "image/jpeg"},
		{".png", "image/png"},
		{".webp", "image/webp"},
	}
	for _, c := range candidates {
		p := filepath.Join(s.coversDir, sha256Hex+c.ext)
		if info, err := os.Stat(p); err == nil && !info.IsDir() {
			return p, c.mime, true
		}
	}
	return "", "", false
}

func (s *Service) cacheCoverFromFile(sha256Hex, audioPath string) {
	if s.coversDir == "" {
		return
	}
	f, err := os.Open(audioPath)
	if err != nil {
		return
	}
	defer f.Close()

	m, err := tag.ReadFrom(f)
	if err != nil {
		return
	}
	pic := m.Picture()
	if pic == nil || len(pic.Data) == 0 {
		_ = os.WriteFile(filepath.Join(s.coversDir, sha256Hex+".none"), nil, 0o644)
		return
	}

	ext := ".jpg"
	switch strings.ToLower(strings.TrimSpace(pic.MIMEType)) {
	case "image/png":
		ext = ".png"
	case "image/webp":
		ext = ".webp"
	default:
		if strings.EqualFold(pic.Ext, "png") {
			ext = ".png"
		} else if strings.EqualFold(pic.Ext, "webp") {
			ext = ".webp"
		}
	}
	_ = os.WriteFile(filepath.Join(s.coversDir, sha256Hex+ext), pic.Data, 0o644)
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
