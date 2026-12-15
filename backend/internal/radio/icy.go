package radio

import (
	"bufio"
	"context"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strings"
	"time"
)

const maxPlaylistBytes = 64 * 1024

var plsFileRe = regexp.MustCompile(`(?i)^File\d+=(.+)$`)

// resolveStreamURL follows HTTP playlist wrappers (.m3u / .pls) to obtain a concrete audio stream URL,
// or reports isHLS=true when the URL or playlist manifest is HTTP Live Streaming (.m3u8 / #EXT-X-).
func resolveStreamURL(ctx context.Context, httpClient *http.Client, rawURL string) (resolvedURL string, isHLS bool, err error) {
	cleanURL, err := ValidateStreamURL(rawURL)
	if err != nil {
		return "", false, err
	}

	u, _ := url.Parse(cleanURL)
	ext := strings.ToLower(path.Ext(u.Path))
	if ext == ".m3u8" {
		return cleanURL, true, nil
	}
	if ext != ".m3u" && ext != ".pls" {
		return cleanURL, false, nil
	}

	reqCtx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, cleanURL, nil)
	if err != nil {
		return cleanURL, false, nil
	}
	req.Header.Set("User-Agent", defaultUserAgent)

	client := newRadioHTTPClient(httpClient)
	resp, err := client.Do(req)
	if err != nil {
		return cleanURL, false, nil
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 400 {
		return cleanURL, false, nil
	}
	ct := strings.ToLower(resp.Header.Get("Content-Type"))
	if strings.Contains(ct, "audio/") && !strings.Contains(ct, "mpegurl") && !strings.Contains(ct, "scpls") {
		if resp.Request != nil && resp.Request.URL != nil {
			return resp.Request.URL.String(), false, nil
		}
		return cleanURL, false, nil
	}

	rawBody, err := io.ReadAll(io.LimitReader(resp.Body, maxPlaylistBytes))
	if err != nil {
		return cleanURL, false, nil
	}
	body := string(rawBody)
	if strings.Contains(body, "#EXT-X-") {
		finalURL := cleanURL
		if resp.Request != nil && resp.Request.URL != nil {
			finalURL = resp.Request.URL.String()
		}
		return finalURL, true, nil
	}

	baseURL := u
	if resp.Request != nil && resp.Request.URL != nil {
		baseURL = resp.Request.URL
	}
	if extracted := extractPlaylistEntryURL(body, ext, baseURL); extracted != "" {
		return extracted, strings.HasSuffix(strings.ToLower(extracted), ".m3u8"), nil
	}
	return cleanURL, false, nil
}

func extractPlaylistEntryURL(body, ext string, baseURL *url.URL) string {
	scanner := bufio.NewScanner(strings.NewReader(body))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") || strings.HasPrefix(line, "[") {
			continue
		}
		candidate := ""
		if ext == ".pls" {
			if m := plsFileRe.FindStringSubmatch(line); len(m) == 2 {
				candidate = strings.TrimSpace(m[1])
			} else {
				continue
			}
		} else if m := plsFileRe.FindStringSubmatch(line); len(m) == 2 {
			candidate = strings.TrimSpace(m[1])
		} else if !strings.Contains(line, "=") {
			candidate = line
		}
		if candidate == "" {
			continue
		}
		if ref, err := url.Parse(candidate); err == nil {
			resolved := candidate
			if !ref.IsAbs() && baseURL != nil {
				resolved = baseURL.ResolveReference(ref).String()
			}
			if valid, vErr := ValidateStreamURL(resolved); vErr == nil {
				return valid
			}
		}
	}
	return ""
}

// icyReader strips interleaved Shoutcast/Icecast metadata blocks from an audio stream
// and invokes onTitle whenever StreamTitle changes.
type icyReader struct {
	rc        io.ReadCloser
	metaint   int
	remaining int
	onTitle   func(string)
	lastTitle string
	metaBuf   []byte
}

func newICYReader(rc io.ReadCloser, metaint int, onTitle func(string)) *icyReader {
	return &icyReader{
		rc:        rc,
		metaint:   metaint,
		remaining: metaint,
		onTitle:   onTitle,
	}
}

func (r *icyReader) Read(p []byte) (int, error) {
	if r.metaint <= 0 {
		return r.rc.Read(p)
	}
	if len(p) == 0 {
		return 0, nil
	}

	for {
		if r.remaining == 0 {
			if err := r.consumeMetadataBlock(); err != nil {
				return 0, err
			}
			r.remaining = r.metaint
		}

		toRead := len(p)
		if toRead > r.remaining {
			toRead = r.remaining
		}
		n, err := r.rc.Read(p[:toRead])
		r.remaining -= n
		if n > 0 || err != nil {
			return n, err
		}
	}
}

func (r *icyReader) Close() error {
	return r.rc.Close()
}

func (r *icyReader) consumeMetadataBlock() error {
	var lenBuf [1]byte
	if _, err := io.ReadFull(r.rc, lenBuf[:]); err != nil {
		return err
	}
	metaLen := int(lenBuf[0]) * 16
	if metaLen == 0 {
		return nil
	}
	if cap(r.metaBuf) < metaLen {
		r.metaBuf = make([]byte, metaLen)
	}
	buf := r.metaBuf[:metaLen]
	if _, err := io.ReadFull(r.rc, buf); err != nil {
		return err
	}
	if title := parseICYStreamTitle(buf); title != "" && title != r.lastTitle {
		r.lastTitle = title
		if r.onTitle != nil {
			r.onTitle(title)
		}
	}
	return nil
}

func parseICYStreamTitle(raw []byte) string {
	s := strings.TrimRight(string(raw), "\x00 ")
	const key = "StreamTitle='"
	idx := strings.Index(s, key)
	if idx < 0 {
		// Case-insensitive fallback
		lower := strings.ToLower(s)
		idx = strings.Index(lower, "streamtitle='")
		if idx < 0 {
			return ""
		}
	}
	rest := s[idx+len(key):]
	if end := strings.Index(rest, "';"); end >= 0 {
		return strings.TrimSpace(rest[:end])
	}
	if end := strings.LastIndexByte(rest, '\''); end >= 0 {
		return strings.TrimSpace(rest[:end])
	}
	return strings.TrimSpace(rest)
}
