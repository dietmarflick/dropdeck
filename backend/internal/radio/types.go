package radio

import (
	"fmt"
	"net/url"
	"strings"

	"github.com/dropdeck/backend/internal/db"
)

// Country represents an ISO 3166-1 country entry returned by Radio Browser.
type Country struct {
	Code         string `json:"code"`
	Name         string `json:"name"`
	StationCount int    `json:"station_count"`
}

// SearchOptions defines parameters for searching internet radio stations.
type SearchOptions struct {
	Query       string
	Scope       string // "country" | "international"
	CountryCode string
	Limit       int
	Offset      int
}

// PlayRequest represents a client request to start streaming a radio station on the backend.
type PlayRequest struct {
	Station       *db.RadioStation  `json:"station,omitempty"`
	StationUUID   string            `json:"station_uuid,omitempty"`
	QueueStations []db.RadioStation `json:"queue_stations,omitempty"`
}

// ValidateStreamURL ensures raw is an http:// or https:// URL with a non-empty host.
func ValidateStreamURL(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", fmt.Errorf("stream URL is required")
	}
	u, err := url.Parse(trimmed)
	if err != nil {
		return "", fmt.Errorf("invalid stream URL: %w", err)
	}
	scheme := strings.ToLower(u.Scheme)
	if (scheme != "http" && scheme != "https") || u.Host == "" {
		return "", fmt.Errorf("stream URL must be http or https")
	}
	return u.String(), nil
}

// VirtualTrack converts a RadioStation into a synthetic db.Track for Player.State().
func VirtualTrack(st db.RadioStation) db.Track {
	uuid := strings.TrimSpace(st.StationUUID)
	name := strings.TrimSpace(st.Name)
	if name == "" {
		name = "Internet Radio"
	}

	return db.Track{
		SHA256:     "radio:" + uuid,
		Ext:        ".radio",
		Title:      name,
		Artist:     stationSubtitleArtist(st),
		Album:      stationFormatSummary(st),
		DurationMs: 0,
	}
}

func stationSubtitleArtist(st db.RadioStation) string {
	tags := primaryTags(st.Tags, 2)
	country := strings.TrimSpace(st.Country)
	if country == "" {
		country = strings.ToUpper(strings.TrimSpace(st.CountryCode))
	}
	switch {
	case country != "" && tags != "":
		return country + " • " + tags
	case country != "":
		return country
	case tags != "":
		return tags
	default:
		return "Internet Radio"
	}
}

func stationFormatSummary(st db.RadioStation) string {
	parts := make([]string, 0, 2)
	if c := strings.TrimSpace(st.Country); c != "" {
		parts = append(parts, c)
	} else if cc := strings.ToUpper(strings.TrimSpace(st.CountryCode)); cc != "" {
		parts = append(parts, cc)
	}
	codec := strings.ToUpper(strings.TrimSpace(st.Codec))
	if codec != "" && st.Bitrate > 0 {
		parts = append(parts, fmt.Sprintf("%s %d kbps", codec, st.Bitrate))
	} else if codec != "" {
		parts = append(parts, codec)
	} else if st.Bitrate > 0 {
		parts = append(parts, fmt.Sprintf("%d kbps", st.Bitrate))
	}
	if len(parts) == 0 {
		return "Internet Radio"
	}
	return strings.Join(parts, " • ")
}

func primaryTags(raw string, max int) string {
	if max <= 0 {
		return ""
	}
	fields := strings.Split(raw, ",")
	out := make([]string, 0, max)
	for _, f := range fields {
		t := strings.TrimSpace(f)
		if t == "" {
			continue
		}
		out = append(out, t)
		if len(out) >= max {
			break
		}
	}
	return strings.Join(out, ", ")
}
