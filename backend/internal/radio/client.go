package radio

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/dropdeck/backend/internal/db"
)

const (
	defaultUserAgent  = "DropDeck/1.0 (https://github.com/dropdeck/dropdeck)"
	maxAPIRespBytes   = 8 << 20 // 8 MB
	countriesCacheTTL = 24 * time.Hour
)

var defaultMirrors = []string{
	"https://de1.api.radio-browser.info",
	"https://de2.api.radio-browser.info",
	"https://fi1.api.radio-browser.info",
}

type rbStation struct {
	StationUUID string `json:"stationuuid"`
	Name        string `json:"name"`
	URL         string `json:"url"`
	URLResolved string `json:"url_resolved"`
	Homepage    string `json:"homepage"`
	Favicon     string `json:"favicon"`
	Country     string `json:"country"`
	CountryCode string `json:"countrycode"`
	Tags        string `json:"tags"`
	Codec       string `json:"codec"`
	Bitrate     int    `json:"bitrate"`
	Votes       int    `json:"votes"`
	ClickCount  int    `json:"clickcount"`
}

type rbCountry struct {
	Name         string `json:"name"`
	ISO3166_1    string `json:"iso_3166_1"`
	StationCount int    `json:"stationcount"`
}

// Client queries the Radio Browser directory API with automatic mirror fallback.
type Client struct {
	baseURL    string
	httpClient *http.Client
	userAgent  string

	countriesMu        sync.Mutex
	cachedCountries    []Country
	countriesFetchedAt time.Time
}

// NewClient constructs a Radio Browser API client. If baseURL is empty, DNS/mirror discovery is used.
func NewClient(baseURL string, httpClient *http.Client) *Client {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 10 * time.Second}
	}
	return &Client{
		baseURL:    strings.TrimRight(strings.TrimSpace(baseURL), "/"),
		httpClient: httpClient,
		userAgent:  defaultUserAgent,
	}
}

// Search queries Radio Browser stations filtered by scope ("country" or "international") and query string.
func (c *Client) Search(ctx context.Context, opts SearchOptions) ([]db.RadioStation, error) {
	limit := opts.Limit
	if limit <= 0 {
		limit = 40
	} else if limit > 100 {
		limit = 100
	}
	offset := opts.Offset
	if offset < 0 {
		offset = 0
	}

	scope := strings.ToLower(strings.TrimSpace(opts.Scope))
	if scope != "international" {
		scope = "country"
	}
	cc := strings.ToUpper(strings.TrimSpace(opts.CountryCode))
	query := strings.TrimSpace(opts.Query)

	baseParams := url.Values{
		"hidebroken": {"true"},
		"order":      {"clickcount"},
		"reverse":    {"true"},
		"limit":      {strconv.Itoa(limit)},
		"offset":     {strconv.Itoa(offset)},
	}
	if scope == "country" && len(cc) == 2 {
		baseParams.Set("countrycode", cc)
	}

	if query == "" {
		raw, err := c.fetchStations(ctx, baseParams)
		if err != nil {
			return nil, err
		}
		return normalizeStations(raw, limit), nil
	}

	nameParams := cloneValues(baseParams)
	nameParams.Set("name", query)
	rawName, err := c.fetchStations(ctx, nameParams)
	if err != nil {
		return nil, err
	}
	merged := normalizeStations(rawName, limit)

	// If name matches are sparse, also include genre/tag matches for the same scope.
	if len(merged) < limit && offset == 0 {
		tagParams := cloneValues(baseParams)
		tagParams.Set("tag", strings.ToLower(query))
		if rawTag, tagErr := c.fetchStations(ctx, tagParams); tagErr == nil {
			merged = mergeStations(merged, normalizeStations(rawTag, limit), limit)
		}
	}

	return merged, nil
}

// ListCountries returns available countries with broken stations hidden, cached in memory for 24 hours.
func (c *Client) ListCountries(ctx context.Context) ([]Country, error) {
	c.countriesMu.Lock()
	if len(c.cachedCountries) > 0 && time.Since(c.countriesFetchedAt) < countriesCacheTTL {
		out := append([]Country(nil), c.cachedCountries...)
		c.countriesMu.Unlock()
		return out, nil
	}
	c.countriesMu.Unlock()

	params := url.Values{
		"order":      {"stationcount"},
		"reverse":    {"true"},
		"hidebroken": {"true"},
	}
	body, err := c.getWithMirrors(ctx, "/json/countries?"+params.Encode())
	if err != nil {
		return nil, err
	}

	var raw []rbCountry
	if err := json.Unmarshal(body, &raw); err != nil {
		return nil, fmt.Errorf("decode radio countries: %w", err)
	}

	seen := make(map[string]struct{}, len(raw))
	out := make([]Country, 0, len(raw))
	for _, rc := range raw {
		code := strings.ToUpper(strings.TrimSpace(rc.ISO3166_1))
		name := strings.TrimSpace(rc.Name)
		if len(code) != 2 || name == "" || rc.StationCount <= 0 {
			continue
		}
		if _, dup := seen[code]; dup {
			continue
		}
		seen[code] = struct{}{}
		out = append(out, Country{
			Code:         code,
			Name:         name,
			StationCount: rc.StationCount,
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].StationCount != out[j].StationCount {
			return out[i].StationCount > out[j].StationCount
		}
		return out[i].Name < out[j].Name
	})

	c.countriesMu.Lock()
	c.cachedCountries = append([]Country(nil), out...)
	c.countriesFetchedAt = time.Now()
	c.countriesMu.Unlock()
	return out, nil
}

// RegisterClick notifies Radio Browser best-effort when a user plays a station.
func (c *Client) RegisterClick(ctx context.Context, stationUUID string) {
	uuid := strings.TrimSpace(stationUUID)
	if uuid == "" {
		return
	}
	clickCtx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	_, _ = c.getWithMirrors(clickCtx, "/json/url/"+url.PathEscape(uuid))
}

func (c *Client) fetchStations(ctx context.Context, params url.Values) ([]rbStation, error) {
	body, err := c.getWithMirrors(ctx, "/json/stations/search?"+params.Encode())
	if err != nil {
		return nil, err
	}
	var raw []rbStation
	if err := json.Unmarshal(body, &raw); err != nil {
		return nil, fmt.Errorf("decode radio stations: %w", err)
	}
	return raw, nil
}

func (c *Client) getWithMirrors(ctx context.Context, pathAndQuery string) ([]byte, error) {
	mirrors := c.resolveMirrors(ctx)
	var lastErr error
	for _, base := range mirrors {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, base+pathAndQuery, nil)
		if err != nil {
			lastErr = err
			continue
		}
		req.Header.Set("User-Agent", c.userAgent)
		req.Header.Set("Accept", "application/json")

		resp, err := c.httpClient.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, maxAPIRespBytes))
		resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}
		if resp.StatusCode >= 500 {
			lastErr = fmt.Errorf("radio directory HTTP %d", resp.StatusCode)
			continue
		}
		if resp.StatusCode >= 400 {
			return nil, fmt.Errorf("radio directory HTTP %d", resp.StatusCode)
		}
		return body, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("no radio directory mirrors available")
	}
	return nil, lastErr
}

func (c *Client) resolveMirrors(ctx context.Context) []string {
	if c.baseURL != "" {
		return []string{c.baseURL}
	}
	seen := make(map[string]struct{}, 6)
	out := make([]string, 0, 6)
	add := func(base string) {
		b := strings.TrimRight(strings.TrimSpace(base), "/")
		if b == "" {
			return
		}
		if _, ok := seen[b]; ok {
			return
		}
		seen[b] = struct{}{}
		out = append(out, b)
	}

	lookupCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	if ips, err := net.DefaultResolver.LookupHost(lookupCtx, "all.api.radio-browser.info"); err == nil {
		for _, ip := range ips {
			if names, rErr := net.DefaultResolver.LookupAddr(lookupCtx, ip); rErr == nil {
				for _, n := range names {
					host := strings.TrimSuffix(strings.TrimSpace(n), ".")
					if host != "" {
						add("https://" + host)
					}
				}
			}
		}
	}
	for _, m := range defaultMirrors {
		add(m)
	}
	return out
}

func normalizeStations(raw []rbStation, limit int) []db.RadioStation {
	out := make([]db.RadioStation, 0, len(raw))
	seen := make(map[string]struct{}, len(raw))
	for _, r := range raw {
		uuid := strings.TrimSpace(r.StationUUID)
		name := strings.TrimSpace(r.Name)
		if uuid == "" || name == "" {
			continue
		}
		if _, dup := seen[uuid]; dup {
			continue
		}
		streamURL := strings.TrimSpace(r.URLResolved)
		if _, err := ValidateStreamURL(streamURL); err != nil {
			streamURL = strings.TrimSpace(r.URL)
			if _, err2 := ValidateStreamURL(streamURL); err2 != nil {
				continue
			}
		}
		seen[uuid] = struct{}{}
		out = append(out, db.RadioStation{
			StationUUID: uuid,
			Name:        name,
			StreamURL:   streamURL,
			Homepage:    strings.TrimSpace(r.Homepage),
			Favicon:     strings.TrimSpace(r.Favicon),
			Country:     strings.TrimSpace(r.Country),
			CountryCode: strings.ToUpper(strings.TrimSpace(r.CountryCode)),
			Tags:        strings.TrimSpace(r.Tags),
			Codec:       strings.ToUpper(strings.TrimSpace(r.Codec)),
			Bitrate:     r.Bitrate,
			Votes:       r.Votes,
			ClickCount:  r.ClickCount,
		})
		if limit > 0 && len(out) >= limit {
			break
		}
	}
	return out
}

func mergeStations(primary, extra []db.RadioStation, limit int) []db.RadioStation {
	seen := make(map[string]struct{}, len(primary)+len(extra))
	merged := make([]db.RadioStation, 0, len(primary)+len(extra))
	for _, st := range primary {
		seen[st.StationUUID] = struct{}{}
		merged = append(merged, st)
	}
	for _, st := range extra {
		if _, ok := seen[st.StationUUID]; ok {
			continue
		}
		seen[st.StationUUID] = struct{}{}
		merged = append(merged, st)
	}
	sort.SliceStable(merged, func(i, j int) bool {
		return merged[i].ClickCount > merged[j].ClickCount
	})
	if limit > 0 && len(merged) > limit {
		merged = merged[:limit]
	}
	return merged
}

func cloneValues(in url.Values) url.Values {
	out := make(url.Values, len(in))
	for k, v := range in {
		cp := make([]string, len(v))
		copy(cp, v)
		out[k] = cp
	}
	return out
}
