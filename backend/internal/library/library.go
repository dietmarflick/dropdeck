package library

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/dhowden/tag"
	"github.com/dropdeck/backend/internal/db"
	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/flac"
	"github.com/gopxl/beep/v2/mp3"
	"github.com/gopxl/beep/v2/vorbis"
	"github.com/gopxl/beep/v2/wav"
	"go.senan.xyz/taglib"
)

var ErrUnsupportedFormat = errors.New("unsupported audio format (supported: .flac, .mp3, .wav, .ogg, .opus, .m4a)")

var supportedExts = map[string]bool{
	".flac": true,
	".mp3":  true,
	".wav":  true,
	".ogg":  true,
	".opus": true,
	".m4a":  true,
}

// Service manages global 1:1 audio storage, SHA-256 deduplication, and metadata extraction.
type Service struct {
	store          *db.Store
	tracksDir      string
	coversDir      string
	ffmpegPath     string
	onTrackCreated func(db.Track)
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
	return &Service{store: store, tracksDir: tracksDir, coversDir: coversDir, ffmpegPath: "ffmpeg"}, nil
}

// SetFFmpegPath configures the ffmpeg binary path used to probe .opus/.m4a durations.
func (s *Service) SetFFmpegPath(path string) {
	if strings.TrimSpace(path) != "" {
		s.ffmpegPath = strings.TrimSpace(path)
	}
}

// SetOnTrackCreated registers an optional callback invoked when a new track is added to the library.
func (s *Service) SetOnTrackCreated(fn func(db.Track)) {
	s.onTrackCreated = fn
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

// UpdateTrackMetadata copies the track to a temp file, rewrites embedded tags using
// go.senan.xyz/taglib (pure-Go Wasm / CGO-free), computes the new SHA-256, atomically
// swaps the audio and cover cache files, and re-keys the database transaction.
func (s *Service) UpdateTrackMetadata(ctx context.Context, oldSHA string, upd db.TrackMetadataUpdate) (db.Track, db.Track, error) {
	oldSHA = strings.ToLower(strings.TrimSpace(oldSHA))
	if oldSHA == "" {
		return db.Track{}, db.Track{}, db.ErrNotFound
	}
	oldTrack, err := s.store.GetTrack(ctx, oldSHA)
	if err != nil {
		return db.Track{}, db.Track{}, err
	}

	if upd.Title != nil && strings.TrimSpace(*upd.Title) == "" {
		return db.Track{}, db.Track{}, fmt.Errorf("title is required")
	}

	// Build normalized overlay matching DB semantics.
	normalized := db.TrackMetadataUpdate{}
	tagOverlay := make(map[string][]string)
	if upd.Title != nil {
		v := strings.TrimSpace(*upd.Title)
		normalized.Title = &v
		tagOverlay[taglib.Title] = []string{v}
	}
	if upd.Artist != nil {
		v := strings.TrimSpace(*upd.Artist)
		if v == "" {
			v = "Unknown Artist"
		}
		normalized.Artist = &v
		tagOverlay[taglib.Artist] = []string{v}
	}
	if upd.Album != nil {
		v := strings.TrimSpace(*upd.Album)
		if v == "" {
			v = "Unknown Album"
		}
		normalized.Album = &v
		tagOverlay[taglib.Album] = []string{v}
	}
	if upd.AlbumArtist != nil {
		v := strings.TrimSpace(*upd.AlbumArtist)
		normalized.AlbumArtist = &v
		if v == "" {
			tagOverlay[taglib.AlbumArtist] = nil
		} else {
			tagOverlay[taglib.AlbumArtist] = []string{v}
		}
	}
	if len(tagOverlay) == 0 {
		return oldTrack, oldTrack, nil
	}

	oldPath := s.TrackFilePath(oldTrack.SHA256, oldTrack.Ext)
	src, err := os.Open(oldPath)
	if err != nil {
		return db.Track{}, db.Track{}, fmt.Errorf("open track file: %w", err)
	}
	tmp, err := os.CreateTemp(s.tracksDir, "retag-*"+oldTrack.Ext)
	if err != nil {
		_ = src.Close()
		return db.Track{}, db.Track{}, fmt.Errorf("create temp file: %w", err)
	}
	tmpPath := tmp.Name()
	cleanupTmp := true
	defer func() {
		if cleanupTmp {
			_ = os.Remove(tmpPath)
		}
	}()

	if _, err := io.Copy(tmp, src); err != nil {
		_ = src.Close()
		_ = tmp.Close()
		return db.Track{}, db.Track{}, fmt.Errorf("copy track file: %w", err)
	}
	_ = src.Close()
	if err := tmp.Close(); err != nil {
		return db.Track{}, db.Track{}, fmt.Errorf("close temp file: %w", err)
	}

	if err := taglib.WriteTags(tmpPath, tagOverlay, 0); err != nil {
		return db.Track{}, db.Track{}, fmt.Errorf("write tags: %w", err)
	}

	// Stream-hash rewritten file.
	retagged, err := os.Open(tmpPath)
	if err != nil {
		return db.Track{}, db.Track{}, fmt.Errorf("open retagged file: %w", err)
	}
	h := sha256.New()
	newSize, err := io.Copy(h, retagged)
	_ = retagged.Close()
	if err != nil {
		return db.Track{}, db.Track{}, fmt.Errorf("hash retagged file: %w", err)
	}
	newSHA := hex.EncodeToString(h.Sum(nil))
	newPath := s.TrackFilePath(newSHA, oldTrack.Ext)

	if newSHA != oldSHA {
		if _, err := s.store.GetTrack(ctx, newSHA); err == nil {
			return db.Track{}, db.Track{}, db.ErrConflict
		}
		if err := os.Rename(tmpPath, newPath); err != nil {
			return db.Track{}, db.Track{}, fmt.Errorf("move retagged file: %w", err)
		}
		cleanupTmp = false
	}

	updated, err := s.store.RekeyAndUpdateTrack(ctx, oldSHA, newSHA, newSize, normalized)
	if err != nil {
		if newSHA != oldSHA {
			_ = os.Remove(newPath)
		}
		return db.Track{}, db.Track{}, err
	}

	if newSHA != oldSHA {
		if s.coversDir != "" {
			for _, coverExt := range []string{".jpg", ".png", ".webp", ".none"} {
				oldCover := filepath.Join(s.coversDir, oldSHA+coverExt)
				newCover := filepath.Join(s.coversDir, newSHA+coverExt)
				if _, err := os.Stat(oldCover); err == nil {
					_ = os.Rename(oldCover, newCover)
				}
			}
		}
		_ = os.Remove(oldPath)
	}

	return oldTrack, updated, nil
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

	meta := s.extractMetadata(destPath, base, ext)
	s.cacheCoverFromFile(sum, destPath)
	newTrack := db.Track{
		SHA256:           sum,
		Ext:              ext,
		OriginalFilename: base,
		Title:            meta.Title,
		Artist:           meta.Artist,
		Album:            meta.Album,
		AlbumArtist:      meta.AlbumArtist,
		Comment:          meta.Comment,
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
	if s.onTrackCreated != nil {
		s.onTrackCreated(stored)
	}
	return stored, true, nil
}

// ImportLocalFile imports an existing local audio file into the deduplicated library and caches cover art if provided.
func (s *Service) ImportLocalFile(ctx context.Context, srcPath, originalFilename, username string, coverData []byte, coverMime string) (db.Track, bool, error) {
	f, err := os.Open(srcPath)
	if err != nil {
		return db.Track{}, false, fmt.Errorf("open import file: %w", err)
	}
	defer f.Close()

	track, created, err := s.SaveUpload(ctx, f, originalFilename, username)
	if err != nil {
		return db.Track{}, false, err
	}

	if len(coverData) > 0 && s.coversDir != "" {
		if _, _, ok := s.findCachedCover(track.SHA256); !ok {
			_ = os.Remove(filepath.Join(s.coversDir, track.SHA256+".none"))
			_ = os.WriteFile(filepath.Join(s.coversDir, track.SHA256+coverExtFromMime(coverMime, "")), coverData, 0o644)
		}
	}
	return track, created, nil
}

type extractedMeta struct {
	Title       string
	Artist      string
	Album       string
	AlbumArtist string
	Comment     string
	TrackNumber int
	DurationMs  int64
}

func (s *Service) extractMetadata(filePath, originalFilename, ext string) extractedMeta {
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
			if c := strings.TrimSpace(m.Comment()); c != "" {
				meta.Comment = c
			}
			trackNum, _ := m.Track()
			meta.TrackNumber = trackNum

			raw := m.Raw()
			if meta.AlbumArtist == "" {
				for _, key := range []string{"album_artist", "albumartist"} {
					if v := rawTagString(raw, key); v != "" {
						meta.AlbumArtist = v
						break
					}
				}
			}
			if meta.TrackNumber == 0 {
				for _, key := range []string{"tracknumber", "track"} {
					if v := rawTagString(raw, key); v != "" {
						if n := parseTrackNumberPrefix(v); n > 0 {
							meta.TrackNumber = n
							break
						}
					}
				}
			}
		}
		f.Close()
	}

	meta.DurationMs = s.decodeDurationMs(filePath, ext)
	return meta
}

func rawTagString(raw map[string]any, key string) string {
	for k, v := range raw {
		if strings.EqualFold(k, key) {
			if s, ok := v.(string); ok {
				return strings.TrimSpace(s)
			}
		}
	}
	return ""
}

func parseTrackNumberPrefix(s string) int {
	if idx := strings.IndexByte(s, '/'); idx >= 0 {
		s = s[:idx]
	}
	n, err := strconv.Atoi(strings.TrimSpace(s))
	if err != nil || n <= 0 {
		return 0
	}
	return n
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

	ext := coverExtFromMime(pic.MIMEType, pic.Ext)
	_ = os.WriteFile(filepath.Join(s.coversDir, sha256Hex+ext), pic.Data, 0o644)
}

func coverExtFromMime(mimeType, fallbackExt string) string {
	switch strings.ToLower(strings.TrimSpace(mimeType)) {
	case "image/png":
		return ".png"
	case "image/webp":
		return ".webp"
	case "image/jpeg", "image/jpg":
		return ".jpg"
	default:
		if strings.EqualFold(fallbackExt, "png") || strings.EqualFold(fallbackExt, ".png") {
			return ".png"
		}
		if strings.EqualFold(fallbackExt, "webp") || strings.EqualFold(fallbackExt, ".webp") {
			return ".webp"
		}
		return ".jpg"
	}
}

func (s *Service) decodeDurationMs(filePath, ext string) int64 {
	lowerExt := strings.ToLower(ext)
	if lowerExt == ".opus" || lowerExt == ".m4a" {
		return probeDurationMs(s.ffmpegPath, filePath)
	}

	f, err := os.Open(filePath)
	if err != nil {
		return 0
	}
	defer f.Close()

	var (
		streamer beep.StreamSeekCloser
		format   beep.Format
	)
	switch lowerExt {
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

var ffmpegDurationRe = regexp.MustCompile(`Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)`)

func probeDurationMs(ffmpegPath, filePath string) int64 {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	ffprobeBin := "ffprobe"
	if ffmpegPath != "" && ffmpegPath != "ffmpeg" {
		dir := filepath.Dir(ffmpegPath)
		base := strings.ToLower(filepath.Base(ffmpegPath))
		if strings.HasSuffix(base, ".exe") {
			ffprobeBin = filepath.Join(dir, "ffprobe.exe")
		} else {
			ffprobeBin = filepath.Join(dir, "ffprobe")
		}
		if _, err := os.Stat(ffprobeBin); err != nil {
			ffprobeBin = "ffprobe"
		}
	}

	if out, err := exec.CommandContext(
		ctx, ffprobeBin,
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		filePath,
	).Output(); err == nil {
		if sec, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64); err == nil && sec > 0 {
			return int64(sec * 1000)
		}
	}

	bin := ffmpegPath
	if bin == "" {
		bin = "ffmpeg"
	}
	out, _ := exec.CommandContext(ctx, bin, "-i", filePath).CombinedOutput()
	if m := ffmpegDurationRe.FindStringSubmatch(string(out)); len(m) == 4 {
		h, _ := strconv.Atoi(m[1])
		min, _ := strconv.Atoi(m[2])
		sec, _ := strconv.ParseFloat(m[3], 64)
		totalSec := float64(h*3600+min*60) + sec
		if totalSec > 0 {
			return int64(totalSec * 1000)
		}
	}
	return 0
}
