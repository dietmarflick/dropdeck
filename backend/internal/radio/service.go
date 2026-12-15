package radio

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/player"
	"github.com/gopxl/beep/v2"
)

const (
	maxStationCacheEntries = 500
	maxFaviconBytes        = 1 << 20 // 1 MB
)

var (
	ErrStationNotFound = errors.New("radio station not found")
	ErrInvalidStation  = errors.New("invalid radio station")
)

// Service coordinates radio station search, per-user favourites, favicon caching, and backend playback.
type Service struct {
	store      *db.Store
	player     player.Player
	client     *Client
	ffmpegPath string
	cacheDir   string
	httpClient *http.Client

	mu            sync.RWMutex
	stationCache  map[string]db.RadioStation
	cacheOrder    []string
	onStreamTitle func(sha256, title string)
}

// NewService creates a radio Service configured from DropDeck runtime config.
func NewService(store *db.Store, p player.Player, cfg config.Config, httpClient *http.Client) *Service {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 10 * time.Second}
	}
	ffPath := strings.TrimSpace(cfg.FFmpegPath)
	if ffPath == "" {
		ffPath = "ffmpeg"
	}
	return &Service{
		store:        store,
		player:       p,
		client:       NewClient(cfg.RadioAPIBaseURL, httpClient),
		ffmpegPath:   ffPath,
		cacheDir:     cfg.RadioCacheDir(),
		httpClient:   httpClient,
		stationCache: make(map[string]db.RadioStation),
	}
}

// SetOnStreamTitle registers a callback invoked when live ICY metadata updates the current song title.
func (s *Service) SetOnStreamTitle(fn func(sha256, title string)) {
	s.mu.Lock()
	s.onStreamTitle = fn
	s.mu.Unlock()
}

// Search queries Radio Browser and caches returned station metadata for immediate playback and favicons.
func (s *Service) Search(ctx context.Context, opts SearchOptions) ([]db.RadioStation, error) {
	stations, err := s.client.Search(ctx, opts)
	if err != nil {
		return nil, err
	}
	s.cacheStations(stations...)
	return stations, nil
}

// ListCountries returns Radio Browser country summaries.
func (s *Service) ListCountries(ctx context.Context) ([]Country, error) {
	return s.client.ListCountries(ctx)
}

// ListFavorites returns username's saved radio stations and warms the in-memory cache.
func (s *Service) ListFavorites(ctx context.Context, username string) ([]db.RadioStation, error) {
	favs, err := s.store.ListRadioFavorites(ctx, username)
	if err != nil {
		return nil, err
	}
	s.cacheStations(favs...)
	return favs, nil
}

// AddFavorite validates and stores a radio station in username's favourites.
func (s *Service) AddFavorite(ctx context.Context, username string, st db.RadioStation) (db.RadioStation, error) {
	st.StationUUID = strings.TrimSpace(st.StationUUID)
	st.Name = strings.TrimSpace(st.Name)
	cleanURL, err := ValidateStreamURL(st.StreamURL)
	if err != nil || st.StationUUID == "" || st.Name == "" {
		return db.RadioStation{}, ErrInvalidStation
	}
	st.StreamURL = cleanURL
	st.CountryCode = strings.ToUpper(strings.TrimSpace(st.CountryCode))

	if err := s.store.UpsertRadioFavorite(ctx, username, st); err != nil {
		return db.RadioStation{}, err
	}
	s.cacheStations(st)
	return s.store.GetRadioFavorite(ctx, username, st.StationUUID)
}

// RemoveFavorite removes stationUUID from username's radio favourites.
func (s *Service) RemoveFavorite(ctx context.Context, username, stationUUID string) error {
	_, err := s.store.DeleteRadioFavorite(ctx, username, stationUUID)
	return err
}

// PlayStation starts playing station directly on the backend player, optionally loading queueStations into the queue.
func (s *Service) PlayStation(
	ctx context.Context,
	username string,
	station db.RadioStation,
	queueStations []db.RadioStation,
) (player.State, error) {
	if s.player == nil {
		return player.State{}, fmt.Errorf("player not configured")
	}

	station.StationUUID = strings.TrimSpace(station.StationUUID)
	station.Name = strings.TrimSpace(station.Name)
	cleanURL, err := ValidateStreamURL(station.StreamURL)
	if err != nil || station.StationUUID == "" || station.Name == "" {
		return player.State{}, ErrInvalidStation
	}
	station.StreamURL = cleanURL

	s.cacheStations(station)
	if len(queueStations) > 0 {
		s.cacheStations(queueStations...)
	}

	queue := make([]db.Track, 0, max(1, len(queueStations)))
	startIdx := -1
	for _, qs := range queueStations {
		if strings.TrimSpace(qs.StationUUID) == "" || strings.TrimSpace(qs.Name) == "" {
			continue
		}
		if _, vErr := ValidateStreamURL(qs.StreamURL); vErr != nil {
			continue
		}
		if qs.StationUUID == station.StationUUID {
			startIdx = len(queue)
		}
		queue = append(queue, VirtualTrack(qs))
	}
	if startIdx < 0 {
		queue = []db.Track{VirtualTrack(station)}
		startIdx = 0
	}

	if err := s.player.ReplaceQueueAndPlayAt(queue, startIdx); err != nil {
		return player.State{}, err
	}

	go s.client.RegisterClick(context.Background(), station.StationUUID)
	return s.player.State(), nil
}

// PlayByUUID resolves a station by UUID (from cache or user's/any saved favourites) and plays it.
func (s *Service) PlayByUUID(ctx context.Context, username, stationUUID string) (player.State, error) {
	uuid := strings.TrimSpace(stationUUID)
	if uuid == "" {
		return player.State{}, ErrStationNotFound
	}
	st, ok := s.resolveStation(ctx, username, uuid)
	if !ok {
		return player.State{}, ErrStationNotFound
	}
	return s.PlayStation(ctx, username, st, nil)
}

// OpenStream implements player.StreamOpener for radio://<uuid> URIs.
func (s *Service) OpenStream(uri string) (beep.StreamSeekCloser, beep.Format, error) {
	uuid := strings.TrimSpace(strings.TrimPrefix(uri, "radio://"))
	if uuid == "" {
		return nil, beep.Format{}, fmt.Errorf("invalid radio URI %q", uri)
	}
	st, ok := s.resolveStation(context.Background(), "", uuid)
	if !ok {
		return nil, beep.Format{}, ErrStationNotFound
	}
	sha := "radio:" + st.StationUUID
	onTitle := func(title string) {
		s.mu.RLock()
		cb := s.onStreamTitle
		s.mu.RUnlock()
		if cb != nil && strings.TrimSpace(title) != "" {
			cb(sha, strings.TrimSpace(title))
		}
	}
	return OpenLiveStream(context.Background(), st.StreamURL, s.ffmpegPath, s.httpClient, onTitle)
}

// GetFaviconPath returns a cached local image path and content type for stationUUID's favicon.
func (s *Service) GetFaviconPath(ctx context.Context, username, stationUUID string) (string, string, error) {
	st, ok := s.resolveStation(ctx, username, strings.TrimSpace(stationUUID))
	if !ok {
		return "", "", db.ErrNotFound
	}
	favURL, err := ValidateStreamURL(st.Favicon)
	if err != nil {
		return "", "", db.ErrNotFound
	}
	if s.cacheDir == "" {
		return "", "", db.ErrNotFound
	}
	if err := os.MkdirAll(s.cacheDir, 0o755); err != nil {
		return "", "", err
	}

	sum := sha256.Sum256([]byte(favURL))
	hashHex := hex.EncodeToString(sum[:])

	if p, mime, found := s.cachedFavicon(hashHex); found {
		if mime == "" {
			return "", "", db.ErrNotFound
		}
		return p, mime, nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, favURL, nil)
	if err != nil {
		s.writeNegativeFavicon(hashHex)
		return "", "", db.ErrNotFound
	}
	req.Header.Set("User-Agent", defaultUserAgent)

	resp, err := s.httpClient.Do(req)
	if err != nil {
		s.writeNegativeFavicon(hashHex)
		return "", "", db.ErrNotFound
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		s.writeNegativeFavicon(hashHex)
		return "", "", db.ErrNotFound
	}

	ct := strings.ToLower(strings.TrimSpace(strings.Split(resp.Header.Get("Content-Type"), ";")[0]))
	ext := extForImageMime(ct)
	if ext == "" {
		s.writeNegativeFavicon(hashHex)
		return "", "", db.ErrNotFound
	}

	data, err := io.ReadAll(io.LimitReader(resp.Body, maxFaviconBytes+1))
	if err != nil || len(data) == 0 || len(data) > maxFaviconBytes {
		s.writeNegativeFavicon(hashHex)
		return "", "", db.ErrNotFound
	}

	dest := filepath.Join(s.cacheDir, hashHex+ext)
	if err := os.WriteFile(dest, data, 0o644); err != nil {
		return "", "", err
	}
	return dest, ct, nil
}

func (s *Service) resolveStation(ctx context.Context, username, uuid string) (db.RadioStation, bool) {
	s.mu.RLock()
	st, ok := s.stationCache[uuid]
	s.mu.RUnlock()
	if ok {
		return st, true
	}

	if s.store != nil {
		if username != "" {
			if fav, err := s.store.GetRadioFavorite(ctx, username, uuid); err == nil {
				s.cacheStations(fav)
				return fav, true
			}
		}
		if fav, err := s.store.FindRadioFavoriteByUUID(ctx, uuid); err == nil {
			s.cacheStations(fav)
			return fav, true
		}
	}
	return db.RadioStation{}, false
}

func (s *Service) cacheStations(stations ...db.RadioStation) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, st := range stations {
		uuid := strings.TrimSpace(st.StationUUID)
		if uuid == "" {
			continue
		}
		if _, exists := s.stationCache[uuid]; !exists {
			s.cacheOrder = append(s.cacheOrder, uuid)
		}
		s.stationCache[uuid] = st
		for len(s.cacheOrder) > maxStationCacheEntries {
			evict := s.cacheOrder[0]
			s.cacheOrder = s.cacheOrder[1:]
			delete(s.stationCache, evict)
		}
	}
}

func (s *Service) cachedFavicon(hashHex string) (string, string, bool) {
	if _, err := os.Stat(filepath.Join(s.cacheDir, hashHex+".none")); err == nil {
		return "", "", true
	}
	candidates := []struct {
		ext  string
		mime string
	}{
		{".png", "image/png"},
		{".jpg", "image/jpeg"},
		{".webp", "image/webp"},
		{".ico", "image/x-icon"},
		{".svg", "image/svg+xml"},
	}
	for _, c := range candidates {
		p := filepath.Join(s.cacheDir, hashHex+c.ext)
		if _, err := os.Stat(p); err == nil {
			return p, c.mime, true
		}
	}
	return "", "", false
}

func (s *Service) writeNegativeFavicon(hashHex string) {
	_ = os.WriteFile(filepath.Join(s.cacheDir, hashHex+".none"), nil, 0o644)
}

func extForImageMime(mime string) string {
	switch mime {
	case "image/png":
		return ".png"
	case "image/jpeg", "image/jpg":
		return ".jpg"
	case "image/webp":
		return ".webp"
	case "image/x-icon", "image/vnd.microsoft.icon":
		return ".ico"
	case "image/svg+xml":
		return ".svg"
	default:
		return ""
	}
}
