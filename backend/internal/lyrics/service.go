package lyrics

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dhowden/tag"
	"github.com/dropdeck/backend/internal/db"
)

const (
	DefaultBaseURL   = "https://lrclib.net"
	defaultUserAgent = "DropDeck/1.0 (https://github.com/dropdeck/dropdeck)"
	maxResponseBytes = 2 << 20 // 2 MB
)

var lrcLineRe = regexp.MustCompile(`(?m)^\s*\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]`)

// TrackPathResolver resolves a stored track SHA-256 and extension to its file path on disk.
type TrackPathResolver func(sha256Hex, ext string) string

type inFlightCall struct {
	done chan struct{}
	res  db.TrackLyrics
	err  error
}

type rateLimitError struct {
	statusCode int
	retryAfter time.Duration
}

func (e *rateLimitError) Error() string {
	return fmt.Sprintf("lrclib returned HTTP %d", e.statusCode)
}

type lrclibRecord struct {
	TrackName    string  `json:"trackName"`
	ArtistName   string  `json:"artistName"`
	AlbumName    string  `json:"albumName"`
	Duration     float64 `json:"duration"`
	Instrumental bool    `json:"instrumental"`
	PlainLyrics  string  `json:"plainLyrics"`
	SyncedLyrics string  `json:"syncedLyrics"`
}

// Service fetches track lyrics from lrclib.net (with embedded tag fallback),
// persists them in SQLite, and processes newly added tracks asynchronously.
type Service struct {
	store       *db.Store
	baseURL     string
	httpClient  *http.Client
	userAgent   string
	resolvePath TrackPathResolver

	intervalMu  sync.RWMutex
	minInterval time.Duration

	queue    chan db.Track
	stopCh   chan struct{}
	stopOnce sync.Once
	wg       sync.WaitGroup

	mu       sync.Mutex
	inFlight map[string]*inFlightCall
}

// NewService constructs a lyrics Service and starts its single background worker.
func NewService(store *db.Store, baseURL string, resolvePath TrackPathResolver, httpClient *http.Client) *Service {
	base := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if base == "" {
		base = DefaultBaseURL
	}
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 10 * time.Second}
	}
	s := &Service{
		store:       store,
		baseURL:     base,
		httpClient:  httpClient,
		userAgent:   defaultUserAgent,
		resolvePath: resolvePath,
		minInterval: 250 * time.Millisecond,
		queue:       make(chan db.Track, 256),
		stopCh:      make(chan struct{}),
		inFlight:    make(map[string]*inFlightCall),
	}
	s.wg.Add(1)
	go s.worker()
	return s
}

// SetMinInterval adjusts the minimum spacing between background worker requests.
func (s *Service) SetMinInterval(d time.Duration) {
	s.intervalMu.Lock()
	s.minInterval = d
	s.intervalMu.Unlock()
}

func (s *Service) getMinInterval() time.Duration {
	s.intervalMu.RLock()
	d := s.minInterval
	s.intervalMu.RUnlock()
	return d
}

// Close stops the background worker and waits for it to drain/exit.
func (s *Service) Close() {
	s.stopOnce.Do(func() {
		close(s.stopCh)
	})
	s.wg.Wait()
}

// EnqueueTrack schedules a newly added track for non-blocking background lyrics lookup.
func (s *Service) EnqueueTrack(track db.Track) {
	select {
	case <-s.stopCh:
		return
	default:
	}

	select {
	case s.queue <- track:
	default:
		log.Printf("warning: lyrics queue full, skipping background lookup for %s", track.SHA256)
	}
}

func (s *Service) worker() {
	defer s.wg.Done()
	var lastRun time.Time
	var backoffUntil time.Time

	for {
		select {
		case <-s.stopCh:
			return
		case track := <-s.queue:
			waitUntil := lastRun.Add(s.getMinInterval())
			if backoffUntil.After(waitUntil) {
				waitUntil = backoffUntil
			}
			if delay := time.Until(waitUntil); delay > 0 {
				timer := time.NewTimer(delay)
				select {
				case <-s.stopCh:
					timer.Stop()
					return
				case <-timer.C:
				}
			}

			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			_, err := s.GetOrFetch(ctx, track, false)
			cancel()
			lastRun = time.Now()

			var rlErr *rateLimitError
			if errors.As(err, &rlErr) && rlErr.retryAfter > 0 {
				backoffUntil = time.Now().Add(rlErr.retryAfter)
			}
		}
	}
}

// GetOrFetch returns cached lyrics from SQLite when available (unless forceRefresh is true
// or the cached status was a transient error), otherwise fetches from lrclib.net and caches.
func (s *Service) GetOrFetch(ctx context.Context, track db.Track, forceRefresh bool) (db.TrackLyrics, error) {
	sha := strings.ToLower(strings.TrimSpace(track.SHA256))
	track.SHA256 = sha

	var existing *db.TrackLyrics
	if cached, err := s.store.GetTrackLyrics(ctx, sha); err == nil {
		existing = &cached
		if !forceRefresh && cached.Status != "error" {
			return cached, nil
		}
	} else if !errors.Is(err, db.ErrNotFound) {
		return db.TrackLyrics{}, err
	}

	s.mu.Lock()
	if call, ok := s.inFlight[sha]; ok {
		s.mu.Unlock()
		select {
		case <-call.done:
			return call.res, call.err
		case <-ctx.Done():
			return db.TrackLyrics{}, ctx.Err()
		}
	}
	call := &inFlightCall{done: make(chan struct{})}
	s.inFlight[sha] = call
	s.mu.Unlock()

	go func() {
		fetchCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()

		res, err := s.fetchAndStore(fetchCtx, track, existing)
		call.res = res
		call.err = err
		close(call.done)

		s.mu.Lock()
		delete(s.inFlight, sha)
		s.mu.Unlock()
	}()

	select {
	case <-call.done:
		return call.res, call.err
	case <-ctx.Done():
		return db.TrackLyrics{}, ctx.Err()
	}
}

func (s *Service) fetchAndStore(ctx context.Context, track db.Track, existing *db.TrackLyrics) (db.TrackLyrics, error) {
	res := db.TrackLyrics{
		TrackSHA256: track.SHA256,
		Source:      "lrclib",
		Status:      "not_found",
		FetchedAt:   time.Now().UTC(),
	}

	var transientErr error
	if hasUsableMetadata(track) {
		rec, found, err := s.lookupLRCLibGet(ctx, track)
		if err != nil {
			transientErr = err
		} else if found {
			res = recordToTrackLyrics(track.SHA256, rec)
		} else {
			rec, found, err = s.lookupLRCLibSearch(ctx, track)
			if err != nil {
				transientErr = err
			} else if found {
				res = recordToTrackLyrics(track.SHA256, rec)
			}
		}
	}

	// Fall back to embedded tag lyrics if LRCLIB did not yield usable lyrics.
	if res.Status == "not_found" {
		if embedded, ok := s.extractEmbeddedLyrics(track); ok {
			res = embedded
		}
	}

	// If upstream failed transiently and we found no embedded fallback:
	// preserve any previously found cached lyrics, or record transient "error" status.
	if res.Status == "not_found" && transientErr != nil {
		if existing != nil && existing.Status != "" && existing.Status != "error" {
			return *existing, transientErr
		}
		res.Status = "error"
		if err := s.store.UpsertTrackLyrics(ctx, res); err != nil {
			return res, err
		}
		return res, transientErr
	}

	if err := s.store.UpsertTrackLyrics(ctx, res); err != nil {
		return res, err
	}
	stored, err := s.store.GetTrackLyrics(ctx, track.SHA256)
	if err == nil {
		return stored, nil
	}
	return res, nil
}

func hasUsableMetadata(t db.Track) bool {
	title := strings.TrimSpace(t.Title)
	artist := strings.TrimSpace(t.Artist)
	if title == "" || artist == "" {
		return false
	}
	if strings.EqualFold(title, "Unknown Track") || strings.EqualFold(artist, "Unknown Artist") {
		return false
	}
	return true
}

func recordToTrackLyrics(sha string, rec lrclibRecord) db.TrackLyrics {
	synced := strings.TrimSpace(rec.SyncedLyrics)
	plain := strings.TrimSpace(rec.PlainLyrics)
	status := "not_found"
	if synced != "" || plain != "" {
		status = "found"
	} else if rec.Instrumental {
		status = "instrumental"
	}
	return db.TrackLyrics{
		TrackSHA256:  sha,
		SyncedLyrics: synced,
		PlainLyrics:  plain,
		Instrumental: rec.Instrumental,
		Source:       "lrclib",
		Status:       status,
		FetchedAt:    time.Now().UTC(),
	}
}

func (s *Service) lookupLRCLibGet(ctx context.Context, track db.Track) (lrclibRecord, bool, error) {
	q := url.Values{}
	q.Set("track_name", strings.TrimSpace(track.Title))
	q.Set("artist_name", strings.TrimSpace(track.Artist))
	if album := strings.TrimSpace(track.Album); album != "" && !strings.EqualFold(album, "Unknown Album") {
		q.Set("album_name", album)
	}
	if track.DurationMs > 0 {
		durSec := int(math.Round(float64(track.DurationMs) / 1000.0))
		if durSec >= 1 && durSec <= 3600 {
			q.Set("duration", strconv.Itoa(durSec))
		}
	}

	endpoint := s.baseURL + "/api/get?" + q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return lrclibRecord{}, false, err
	}
	req.Header.Set("User-Agent", s.userAgent)
	req.Header.Set("Accept", "application/json")

	resp, err := s.httpClient.Do(req)
	if err != nil {
		return lrclibRecord{}, false, err
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		return lrclibRecord{}, false, nil
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable {
		return lrclibRecord{}, false, &rateLimitError{
			statusCode: resp.StatusCode,
			retryAfter: parseRetryAfter(resp.Header.Get("Retry-After")),
		}
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return lrclibRecord{}, false, fmt.Errorf("lrclib /api/get returned HTTP %d", resp.StatusCode)
	}

	var rec lrclibRecord
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxResponseBytes)).Decode(&rec); err != nil {
		return lrclibRecord{}, false, fmt.Errorf("decode lrclib /api/get: %w", err)
	}
	if strings.TrimSpace(rec.SyncedLyrics) == "" && strings.TrimSpace(rec.PlainLyrics) == "" && !rec.Instrumental {
		return lrclibRecord{}, false, nil
	}
	return rec, true, nil
}

func (s *Service) lookupLRCLibSearch(ctx context.Context, track db.Track) (lrclibRecord, bool, error) {
	q := url.Values{}
	q.Set("track_name", strings.TrimSpace(track.Title))
	q.Set("artist_name", strings.TrimSpace(track.Artist))

	endpoint := s.baseURL + "/api/search?" + q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return lrclibRecord{}, false, err
	}
	req.Header.Set("User-Agent", s.userAgent)
	req.Header.Set("Accept", "application/json")

	resp, err := s.httpClient.Do(req)
	if err != nil {
		return lrclibRecord{}, false, err
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		return lrclibRecord{}, false, nil
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode == http.StatusServiceUnavailable {
		return lrclibRecord{}, false, &rateLimitError{
			statusCode: resp.StatusCode,
			retryAfter: parseRetryAfter(resp.Header.Get("Retry-After")),
		}
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return lrclibRecord{}, false, fmt.Errorf("lrclib /api/search returned HTTP %d", resp.StatusCode)
	}

	var records []lrclibRecord
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxResponseBytes)).Decode(&records); err != nil {
		return lrclibRecord{}, false, fmt.Errorf("decode lrclib /api/search: %w", err)
	}

	return pickBestSearchCandidate(records, track.DurationMs)
}

func pickBestSearchCandidate(records []lrclibRecord, durationMs int64) (lrclibRecord, bool, error) {
	targetSec := float64(durationMs) / 1000.0
	hasDuration := durationMs > 0

	bestIdx := -1
	bestTier := 99
	bestDiff := math.MaxFloat64

	for i, rec := range records {
		hasSynced := strings.TrimSpace(rec.SyncedLyrics) != ""
		hasPlain := strings.TrimSpace(rec.PlainLyrics) != ""
		if !hasSynced && !hasPlain && !rec.Instrumental {
			continue
		}

		diff := 0.0
		if hasDuration && rec.Duration > 0 {
			diff = math.Abs(rec.Duration - targetSec)
		}

		var tier int
		switch {
		case hasSynced && (!hasDuration || rec.Duration <= 0 || diff <= 5):
			tier = 0
		case hasSynced && diff <= 10:
			tier = 1
		case hasPlain && (!hasDuration || rec.Duration <= 0 || diff <= 5):
			tier = 2
		case hasPlain && diff <= 10:
			tier = 3
		case hasSynced:
			tier = 4
		case hasPlain:
			tier = 5
		default:
			tier = 6 // instrumental
		}

		if tier < bestTier || (tier == bestTier && diff < bestDiff) {
			bestIdx = i
			bestTier = tier
			bestDiff = diff
		}
	}

	if bestIdx == -1 {
		return lrclibRecord{}, false, nil
	}
	return records[bestIdx], true, nil
}

func (s *Service) extractEmbeddedLyrics(track db.Track) (db.TrackLyrics, bool) {
	if s.resolvePath == nil || track.SHA256 == "" || track.Ext == "" {
		return db.TrackLyrics{}, false
	}
	p := s.resolvePath(track.SHA256, track.Ext)
	if p == "" {
		return db.TrackLyrics{}, false
	}
	f, err := os.Open(p)
	if err != nil {
		return db.TrackLyrics{}, false
	}
	defer f.Close()

	m, err := tag.ReadFrom(f)
	if err != nil {
		return db.TrackLyrics{}, false
	}
	raw := strings.TrimSpace(m.Lyrics())
	if raw == "" {
		return db.TrackLyrics{}, false
	}

	out := db.TrackLyrics{
		TrackSHA256: track.SHA256,
		Source:      "embedded",
		Status:      "found",
		FetchedAt:   time.Now().UTC(),
	}
	if lrcLineRe.MatchString(raw) {
		out.SyncedLyrics = raw
	} else {
		out.PlainLyrics = raw
	}
	return out, true
}

func parseRetryAfter(val string) time.Duration {
	val = strings.TrimSpace(val)
	if val == "" {
		return 0
	}
	if secs, err := strconv.Atoi(val); err == nil && secs > 0 {
		return time.Duration(secs) * time.Second
	}
	return 0
}
