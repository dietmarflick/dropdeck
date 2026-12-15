package cd

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

const (
	defaultMusicBrainzURL = "https://musicbrainz.org/ws/2"
	defaultCoverArtURL    = "https://coverartarchive.org"
	defaultUserAgent      = "DropDeck/1.0 ( https://github.com/dietmarflick/dropdeck )"
	maxCoverSizeBytes     = 10 << 20 // 10 MB
	metadataCacheVersion  = 2
)

type TrackMeta struct {
	Number int
	Title  string
	Artist string
}

type ReleaseDetail struct {
	ID              string
	Title           string
	Artist          string
	Date            string
	Country         string
	Tracks          []TrackMeta
	ExactMatch      bool
	MatchDistanceMs int64
}

type LookupResult struct {
	CacheVersion int
	DiscID       string
	Releases     []ReleaseDetail
}

// MetadataClient fetches CD track metadata from MusicBrainz and cover art from Cover Art Archive.
type MetadataClient struct {
	httpClient  *http.Client
	mbBaseURL   string
	caaBaseURL  string
	userAgent   string
	cacheDir    string
	retryDelays []time.Duration
}

func defaultHTTPClient() *http.Client {
	return &http.Client{
		Timeout: 20 * time.Second,
		Transport: &http.Transport{
			DialContext: (&net.Dialer{
				Timeout:   10 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 15 * time.Second,
			IdleConnTimeout:       30 * time.Second,
		},
	}
}

func NewMetadataClient(cacheDir string) *MetadataClient {
	return &MetadataClient{
		httpClient:  defaultHTTPClient(),
		mbBaseURL:   defaultMusicBrainzURL,
		caaBaseURL:  defaultCoverArtURL,
		userAgent:   defaultUserAgent,
		cacheDir:    cacheDir,
		retryDelays: []time.Duration{800 * time.Millisecond, 1600 * time.Millisecond, 3200 * time.Millisecond},
	}
}

// NewMetadataClientWithURLs constructs a MetadataClient with custom base URLs (for testing).
func NewMetadataClientWithURLs(cacheDir, mbBaseURL, caaBaseURL string, httpClient *http.Client) *MetadataClient {
	if httpClient == nil {
		httpClient = defaultHTTPClient()
	}
	return &MetadataClient{
		httpClient:  httpClient,
		mbBaseURL:   strings.TrimRight(mbBaseURL, "/"),
		caaBaseURL:  strings.TrimRight(caaBaseURL, "/"),
		userAgent:   defaultUserAgent,
		cacheDir:    cacheDir,
		retryDelays: []time.Duration{800 * time.Millisecond, 1600 * time.Millisecond, 3200 * time.Millisecond},
	}
}

type mbDiscResponse struct {
	ID       string      `json:"id"`
	Releases []mbRelease `json:"releases"`
}

type mbRelease struct {
	ID           string           `json:"id"`
	Title        string           `json:"title"`
	Date         string           `json:"date"`
	Country      string           `json:"country"`
	ArtistCredit []mbArtistCredit `json:"artist-credit"`
	Media        []mbMedium       `json:"media"`
}

type mbArtistCredit struct {
	Name       string `json:"name"`
	JoinPhrase string `json:"joinphrase"`
	Artist     struct {
		Name string `json:"name"`
	} `json:"artist"`
}

type mbMedium struct {
	TrackCount int       `json:"track-count"`
	Discs      []mbDisc  `json:"discs"`
	Tracks     []mbTrack `json:"tracks"`
}

type mbDisc struct {
	ID string `json:"id"`
}

type mbTrack struct {
	Position     int              `json:"position"`
	Number       string           `json:"number"`
	Title        string           `json:"title"`
	Length       int              `json:"length"`
	ArtistCredit []mbArtistCredit `json:"artist-credit"`
	Recording    *struct {
		Title        string           `json:"title"`
		Length       int              `json:"length"`
		ArtistCredit []mbArtistCredit `json:"artist-credit"`
	} `json:"recording"`
}

func joinArtistCredit(credits []mbArtistCredit) string {
	if len(credits) == 0 {
		return ""
	}
	var b strings.Builder
	for _, c := range credits {
		name := c.Name
		if name == "" {
			name = c.Artist.Name
		}
		b.WriteString(name)
		b.WriteString(c.JoinPhrase)
	}
	return strings.TrimSpace(b.String())
}

func formatMusicBrainzTOC(toc TOC) string {
	audio := toc.AudioTracks()
	if len(audio) == 0 {
		return ""
	}
	first := audio[0].Number
	last := audio[len(audio)-1].Number
	leadoutOffset := toc.LeadoutLBA + 150
	for _, tr := range toc.Tracks {
		if !tr.IsAudio && tr.Number == last+1 {
			leadoutOffset = tr.StartLBA + 150 - 11400
			break
		}
	}
	parts := make([]string, 0, 3+len(audio))
	parts = append(parts, strconv.Itoa(first), strconv.Itoa(last), strconv.Itoa(leadoutOffset))
	for _, tr := range audio {
		parts = append(parts, strconv.Itoa(tr.StartLBA+150))
	}
	return strings.Join(parts, "+")
}

func (c *MetadataClient) metaCachePath(discID string) string {
	if c.cacheDir == "" || discID == "" {
		return ""
	}
	return filepath.Join(c.cacheDir, discID+".json")
}

func (c *MetadataClient) loadCachedMetadata(discID string) (*LookupResult, bool) {
	p := c.metaCachePath(discID)
	if p == "" {
		return nil, false
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return nil, false
	}
	var res LookupResult
	if err := json.Unmarshal(raw, &res); err != nil || len(res.Releases) == 0 {
		return nil, false
	}
	if res.CacheVersion < metadataCacheVersion {
		return nil, false
	}
	return &res, true
}

// ClearMetadataCache removes cached track metadata JSON and cover art for discID.
func (c *MetadataClient) ClearMetadataCache(discID string) {
	if p := c.metaCachePath(discID); p != "" {
		_ = os.Remove(p)
	}
	c.ClearCoverCache(discID)
}

func (c *MetadataClient) saveCachedMetadata(res *LookupResult) {
	p := c.metaCachePath(res.DiscID)
	if p == "" {
		return
	}
	_ = os.MkdirAll(c.cacheDir, 0o755)
	data, err := json.Marshal(res)
	if err != nil {
		return
	}
	tmp := p + ".tmp"
	if err := os.WriteFile(tmp, data, 0o644); err == nil {
		_ = os.Rename(tmp, p)
	}
}

func isRetryableStatus(code int) bool {
	return code == http.StatusTooManyRequests ||
		code == http.StatusInternalServerError ||
		code == http.StatusBadGateway ||
		code == http.StatusServiceUnavailable ||
		code == http.StatusGatewayTimeout
}

func retryDelayForResponse(resp *http.Response, fallback time.Duration) time.Duration {
	if resp != nil {
		if raw := strings.TrimSpace(resp.Header.Get("Retry-After")); raw != "" {
			if secs, err := strconv.Atoi(raw); err == nil && secs > 0 {
				d := time.Duration(secs) * time.Second
				if d > 5*time.Second {
					d = 5 * time.Second
				}
				return d
			}
		}
	}
	return fallback
}

func sleepWithContext(ctx context.Context, d time.Duration) error {
	if d <= 0 {
		return nil
	}
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}

func (c *MetadataClient) LookupDisc(ctx context.Context, discID string, trackCount int) (*LookupResult, error) {
	return c.LookupDiscWithTOC(ctx, discID, trackCount, nil, false)
}

func (c *MetadataClient) LookupDiscWithTOC(ctx context.Context, discID string, trackCount int, toc *TOC, forceRefresh bool) (*LookupResult, error) {
	if !forceRefresh {
		if cached, ok := c.loadCachedMetadata(discID); ok {
			return cached, nil
		}
	}

	reqURL := fmt.Sprintf("%s/discid/%s?inc=artist-credits+recordings&fmt=json", c.mbBaseURL, discID)
	if toc != nil {
		if tocStr := formatMusicBrainzTOC(*toc); tocStr != "" {
			reqURL += "&toc=" + tocStr
		}
	}

	maxAttempts := 1 + len(c.retryDelays)
	var lastErr error
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if attempt > 0 {
			delay := c.retryDelays[attempt-1]
			if err := sleepWithContext(ctx, delay); err != nil {
				return nil, err
			}
		}

		req, err := http.NewRequestWithContext(ctx, http.MethodGet, reqURL, nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("User-Agent", c.userAgent)
		req.Header.Set("Accept", "application/json")
		if attempt > 0 {
			req.Close = true
		}

		resp, err := c.httpClient.Do(req)
		if err != nil {
			lastErr = err
			log.Printf("cd: musicbrainz lookup attempt %d/%d for %s failed: %v", attempt+1, maxAttempts, discID, err)
			continue
		}

		if resp.StatusCode == http.StatusNotFound {
			resp.Body.Close()
			return nil, ErrDiscNotFound
		}
		if isRetryableStatus(resp.StatusCode) {
			waitHint := retryDelayForResponse(resp, 0)
			resp.Body.Close()
			lastErr = fmt.Errorf("musicbrainz returned HTTP %d", resp.StatusCode)
			log.Printf("cd: musicbrainz lookup attempt %d/%d for %s returned HTTP %d", attempt+1, maxAttempts, discID, resp.StatusCode)
			if waitHint > 0 && attempt+1 < maxAttempts {
				if err := sleepWithContext(ctx, waitHint); err != nil {
					return nil, err
				}
			}
			continue
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			resp.Body.Close()
			return nil, fmt.Errorf("musicbrainz returned HTTP %d", resp.StatusCode)
		}

		var parsed mbDiscResponse
		err = json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&parsed)
		resp.Body.Close()
		if err != nil {
			lastErr = fmt.Errorf("decode musicbrainz response: %w", err)
			log.Printf("cd: musicbrainz decode attempt %d/%d for %s failed: %v", attempt+1, maxAttempts, discID, err)
			continue
		}

		releases := parseMBReleases(parsed, discID, trackCount, toc)
		if len(releases) == 0 {
			if len(parsed.Releases) > 0 {
				log.Printf("cd: rejected %d unverified fuzzy MusicBrainz release(s) for %s", len(parsed.Releases), discID)
			}
			return nil, ErrDiscNotFound
		}
		res := &LookupResult{
			CacheVersion: metadataCacheVersion,
			DiscID:       discID,
			Releases:     releases,
		}
		c.saveCachedMetadata(res)
		return res, nil
	}

	if lastErr == nil {
		lastErr = fmt.Errorf("musicbrainz lookup failed")
	}
	return nil, lastErr
}

func parseMBReleases(parsed mbDiscResponse, discID string, trackCount int, toc *TOC) []ReleaseDetail {
	var cdDurationsMs []int64
	if toc != nil {
		audio := toc.AudioTracks()
		cdDurationsMs = make([]int64, 0, len(audio))
		for _, tr := range audio {
			sectors := tr.EndLBA - tr.StartLBA
			if sectors < 0 {
				sectors = 0
			}
			cdDurationsMs = append(cdDurationsMs, int64(sectors)*1000/SectorsPerSecond)
		}
	}

	releases := make([]ReleaseDetail, 0, len(parsed.Releases))
	for _, rel := range parsed.Releases {
		medium, exactMatch, distMs := selectMatchingMedium(rel.Media, parsed.ID, discID, trackCount, cdDurationsMs)
		if medium == nil {
			continue
		}
		relArtist := joinArtistCredit(rel.ArtistCredit)
		if relArtist == "" {
			relArtist = "Unknown Artist"
		}
		tracks := make([]TrackMeta, 0, len(medium.Tracks))
		for idx, tr := range medium.Tracks {
			num := tr.Position
			if num <= 0 {
				num = idx + 1
			}
			title := strings.TrimSpace(tr.Title)
			if title == "" && tr.Recording != nil {
				title = strings.TrimSpace(tr.Recording.Title)
			}
			if title == "" {
				title = fmt.Sprintf("Track %d", num)
			}
			trArtist := joinArtistCredit(tr.ArtistCredit)
			if trArtist == "" && tr.Recording != nil {
				trArtist = joinArtistCredit(tr.Recording.ArtistCredit)
			}
			if trArtist == "" {
				trArtist = relArtist
			}
			tracks = append(tracks, TrackMeta{
				Number: num,
				Title:  title,
				Artist: trArtist,
			})
		}

		year := strings.TrimSpace(rel.Date)
		if len(year) > 4 {
			year = year[:4]
		}
		releases = append(releases, ReleaseDetail{
			ID:              rel.ID,
			Title:           strings.TrimSpace(rel.Title),
			Artist:          relArtist,
			Date:            year,
			Country:         strings.TrimSpace(rel.Country),
			Tracks:          tracks,
			ExactMatch:      exactMatch,
			MatchDistanceMs: distMs,
		})
	}

	sort.SliceStable(releases, func(i, j int) bool {
		if releases[i].ExactMatch != releases[j].ExactMatch {
			return releases[i].ExactMatch
		}
		return releases[i].MatchDistanceMs < releases[j].MatchDistanceMs
	})
	return releases
}

func mbTrackDurationMs(tr mbTrack) int64 {
	if tr.Length > 0 {
		return int64(tr.Length)
	}
	if tr.Recording != nil && tr.Recording.Length > 0 {
		return int64(tr.Recording.Length)
	}
	return 0
}

func abs64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

func hasExclusiveOtherDiscID(discs []mbDisc, discID string) bool {
	if len(discs) == 0 {
		return false
	}
	hasOther := false
	for _, d := range discs {
		if d.ID == discID {
			return false
		}
		if d.ID != "" {
			hasOther = true
		}
	}
	return hasOther
}

func selectMatchingMedium(media []mbMedium, responseDiscID, discID string, trackCount int, cdDurationsMs []int64) (*mbMedium, bool, int64) {
	// Priority 1: exact DiscID listed on a medium.
	for i := range media {
		for _, d := range media[i].Discs {
			if d.ID == discID {
				return &media[i], true, 0
			}
		}
	}

	// Priority 2: exact top-level DiscID without conflicting disc IDs on the medium.
	if responseDiscID == discID && discID != "" {
		for i := range media {
			m := &media[i]
			if hasExclusiveOtherDiscID(m.Discs, discID) {
				continue
			}
			countOK := trackCount <= 0 || len(m.Tracks) == trackCount || (len(m.Tracks) == 0 && m.TrackCount == trackCount)
			if countOK {
				return m, true, 0
			}
		}
		return nil, false, 0
	}

	// Priority 3: fuzzy TOC match — validate strict track count & track durations.
	if len(cdDurationsMs) < 3 {
		return nil, false, 0
	}

	var bestMedium *mbMedium
	var bestDist int64
	for i := range media {
		m := &media[i]
		if len(m.Tracks) != len(cdDurationsMs) {
			continue
		}
		var sumDiff, maxDiff, totalCD, totalMB int64
		valid := true
		for idx, tr := range m.Tracks {
			mbMs := mbTrackDurationMs(tr)
			if mbMs <= 0 {
				valid = false
				break
			}
			cdMs := cdDurationsMs[idx]
			diff := abs64(cdMs - mbMs)
			sumDiff += diff
			if diff > maxDiff {
				maxDiff = diff
			}
			totalCD += cdMs
			totalMB += mbMs
		}
		if !valid {
			continue
		}
		avgDiff := sumDiff / int64(len(cdDurationsMs))
		totalDiff := abs64(totalCD - totalMB)
		if maxDiff > 5000 || avgDiff > 2500 || totalDiff > 10000 {
			continue
		}
		if bestMedium == nil || sumDiff < bestDist {
			bestMedium = m
			bestDist = sumDiff
		}
	}
	if bestMedium != nil {
		return bestMedium, false, bestDist
	}
	return nil, false, 0
}

func (c *MetadataClient) CachedCover(discID string) (string, string, bool) {
	if c.cacheDir == "" || discID == "" {
		return "", "", false
	}
	candidates := []struct {
		ext  string
		mime string
	}{
		{".jpg", "image/jpeg"},
		{".png", "image/png"},
		{".webp", "image/webp"},
	}
	for _, cand := range candidates {
		p := filepath.Join(c.cacheDir, discID+cand.ext)
		if info, err := os.Stat(p); err == nil && !info.IsDir() && info.Size() > 0 {
			return p, cand.mime, true
		}
	}
	return "", "", false
}

func (c *MetadataClient) ClearCoverCache(discID string) {
	if c.cacheDir == "" || discID == "" {
		return
	}
	for _, ext := range []string{".jpg", ".png", ".webp"} {
		_ = os.Remove(filepath.Join(c.cacheDir, discID+ext))
	}
}

func (c *MetadataClient) FetchCover(ctx context.Context, discID, releaseID string, force bool) (string, string, error) {
	if releaseID == "" || discID == "" {
		return "", "", fmt.Errorf("discID and releaseID are required")
	}
	if !force {
		if p, mime, ok := c.CachedCover(discID); ok {
			return p, mime, nil
		}
	} else {
		c.ClearCoverCache(discID)
	}

	if c.cacheDir != "" {
		if err := os.MkdirAll(c.cacheDir, 0o755); err != nil {
			return "", "", err
		}
	}

	endpoints := []string{
		fmt.Sprintf("%s/release/%s/front-500", c.caaBaseURL, releaseID),
		fmt.Sprintf("%s/release/%s/front", c.caaBaseURL, releaseID),
	}

	var data []byte
	var contentType string
	var lastErr error
	for _, url := range endpoints {
		for attempt := 0; attempt < 2; attempt++ {
			if attempt > 0 {
				if err := sleepWithContext(ctx, 500*time.Millisecond); err != nil {
					return "", "", err
				}
			}
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
			if err != nil {
				lastErr = err
				break
			}
			req.Header.Set("User-Agent", c.userAgent)
			if attempt > 0 {
				req.Close = true
			}
			resp, err := c.httpClient.Do(req)
			if err != nil {
				lastErr = err
				continue
			}
			if resp.StatusCode == http.StatusNotFound {
				resp.Body.Close()
				lastErr = ErrDiscNotFound
				break
			}
			if isRetryableStatus(resp.StatusCode) {
				resp.Body.Close()
				lastErr = fmt.Errorf("cover art archive returned HTTP %d", resp.StatusCode)
				continue
			}
			if resp.StatusCode < 200 || resp.StatusCode >= 300 {
				resp.Body.Close()
				lastErr = fmt.Errorf("cover art archive returned HTTP %d", resp.StatusCode)
				break
			}
			body, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverSizeBytes))
			ct := resp.Header.Get("Content-Type")
			resp.Body.Close()
			if err != nil || len(body) == 0 {
				lastErr = err
				continue
			}
			data = body
			contentType = ct
			break
		}
		if len(data) > 0 {
			break
		}
	}
	if len(data) == 0 {
		if lastErr == nil {
			lastErr = ErrDiscNotFound
		}
		return "", "", lastErr
	}

	detected := strings.ToLower(strings.TrimSpace(strings.Split(contentType, ";")[0]))
	if detected == "" || detected == "application/octet-stream" {
		detected = http.DetectContentType(data)
	}
	ext := ".jpg"
	mime := "image/jpeg"
	switch detected {
	case "image/png":
		ext = ".png"
		mime = "image/png"
	case "image/webp":
		ext = ".webp"
		mime = "image/webp"
	case "image/jpeg", "image/jpg":
		ext = ".jpg"
		mime = "image/jpeg"
	default:
		sniff := http.DetectContentType(data)
		if strings.HasPrefix(sniff, "image/png") {
			ext = ".png"
			mime = "image/png"
		} else if strings.HasPrefix(sniff, "image/webp") {
			ext = ".webp"
			mime = "image/webp"
		} else if !strings.HasPrefix(sniff, "image/") {
			return "", "", fmt.Errorf("unsupported cover content type %q", detected)
		}
	}

	if c.cacheDir == "" {
		return "", "", fmt.Errorf("cd cache dir unavailable")
	}
	dest := filepath.Join(c.cacheDir, discID+ext)
	if err := os.WriteFile(dest, data, 0o644); err != nil {
		return "", "", err
	}
	return dest, mime, nil
}
