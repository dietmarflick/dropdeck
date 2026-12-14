package cd

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	defaultMusicBrainzURL = "https://musicbrainz.org/ws/2"
	defaultCoverArtURL    = "https://coverartarchive.org"
	defaultUserAgent      = "DropDeck/1.0 (https://github.com/dropdeck/dropdeck)"
	maxCoverSizeBytes     = 10 << 20 // 10 MB
)

type TrackMeta struct {
	Number int
	Title  string
	Artist string
}

type ReleaseDetail struct {
	ID      string
	Title   string
	Artist  string
	Date    string
	Country string
	Tracks  []TrackMeta
}

type LookupResult struct {
	DiscID   string
	Releases []ReleaseDetail
}

// MetadataClient fetches CD track metadata from MusicBrainz and cover art from Cover Art Archive.
type MetadataClient struct {
	httpClient *http.Client
	mbBaseURL  string
	caaBaseURL string
	userAgent  string
	cacheDir   string
}

func NewMetadataClient(cacheDir string) *MetadataClient {
	return &MetadataClient{
		httpClient: &http.Client{Timeout: 10 * time.Second},
		mbBaseURL:  defaultMusicBrainzURL,
		caaBaseURL: defaultCoverArtURL,
		userAgent:  defaultUserAgent,
		cacheDir:   cacheDir,
	}
}

// NewMetadataClientWithURLs constructs a MetadataClient with custom base URLs (for testing).
func NewMetadataClientWithURLs(cacheDir, mbBaseURL, caaBaseURL string, httpClient *http.Client) *MetadataClient {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 10 * time.Second}
	}
	return &MetadataClient{
		httpClient: httpClient,
		mbBaseURL:  strings.TrimRight(mbBaseURL, "/"),
		caaBaseURL: strings.TrimRight(caaBaseURL, "/"),
		userAgent:  defaultUserAgent,
		cacheDir:   cacheDir,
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
	ArtistCredit []mbArtistCredit `json:"artist-credit"`
	Recording    *struct {
		Title        string           `json:"title"`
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

func (c *MetadataClient) LookupDisc(ctx context.Context, discID string, trackCount int) (*LookupResult, error) {
	url := fmt.Sprintf("%s/discid/%s?inc=artist-credits+recordings&fmt=json", c.mbBaseURL, discID)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", c.userAgent)
	req.Header.Set("Accept", "application/json")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusNotFound {
		return nil, ErrDiscNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, fmt.Errorf("musicbrainz returned HTTP %d", resp.StatusCode)
	}

	var parsed mbDiscResponse
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&parsed); err != nil {
		return nil, fmt.Errorf("decode musicbrainz response: %w", err)
	}

	releases := make([]ReleaseDetail, 0, len(parsed.Releases))
	for _, rel := range parsed.Releases {
		medium := pickMedium(rel.Media, discID, trackCount)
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
			ID:      rel.ID,
			Title:   strings.TrimSpace(rel.Title),
			Artist:  relArtist,
			Date:    year,
			Country: strings.TrimSpace(rel.Country),
			Tracks:  tracks,
		})
	}

	if len(releases) == 0 {
		return nil, ErrDiscNotFound
	}
	return &LookupResult{
		DiscID:   discID,
		Releases: releases,
	}, nil
}

func pickMedium(media []mbMedium, discID string, trackCount int) *mbMedium {
	for i := range media {
		for _, d := range media[i].Discs {
			if d.ID == discID {
				return &media[i]
			}
		}
	}
	for i := range media {
		if len(media[i].Tracks) == trackCount || media[i].TrackCount == trackCount {
			return &media[i]
		}
	}
	if len(media) > 0 {
		return &media[0]
	}
	return nil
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
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("User-Agent", c.userAgent)
		resp, err := c.httpClient.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		if resp.StatusCode == http.StatusNotFound {
			resp.Body.Close()
			lastErr = ErrDiscNotFound
			continue
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			resp.Body.Close()
			lastErr = fmt.Errorf("cover art archive returned HTTP %d", resp.StatusCode)
			continue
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
