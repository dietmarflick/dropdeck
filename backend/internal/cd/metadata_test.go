package cd

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func makeTinyPNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 8, 8))
	img.Set(0, 0, color.RGBA{R: 120, G: 80, B: 240, A: 255})
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("encode png: %v", err)
	}
	return buf.Bytes()
}

func TestMetadataClientLookupAndCoverCache(t *testing.T) {
	pngBytes := makeTinyPNG(t)
	var coverCalls int

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/ws/2/discid/testdisc123":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"id": "testdisc123",
				"releases": [
					{
						"id": "rel-1",
						"title": "Demo Album",
						"date": "2024-05-01",
						"country": "DE",
						"artist-credit": [{"name": "Artist One", "joinphrase": ""}],
						"media": [
							{
								"track-count": 2,
								"discs": [{"id": "other-disc"}],
								"tracks": [
									{"position": 1, "title": "Wrong Disc Track"}
								]
							},
							{
								"track-count": 2,
								"discs": [{"id": "testdisc123"}],
								"tracks": [
									{"position": 1, "title": "Opening", "artist-credit": [{"name": "Artist One", "joinphrase": ""}]},
									{"position": 2, "title": "Finale", "recording": {"title": "Finale", "artist-credit": [{"name": "Guest", "joinphrase": ""}]}}
								]
							}
						]
					}
				]
			}`))
		case "/caa/release/rel-1/front-500":
			coverCalls++
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write(pngBytes)
		case "/ws/2/discid/missing":
			http.NotFound(w, r)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	cacheDir := t.TempDir()
	client := NewMetadataClientWithURLs(cacheDir, srv.URL+"/ws/2", srv.URL+"/caa", srv.Client())

	res, err := client.LookupDisc(context.Background(), "testdisc123", 2)
	if err != nil {
		t.Fatalf("LookupDisc: %v", err)
	}
	if len(res.Releases) != 1 {
		t.Fatalf("expected 1 release, got %d", len(res.Releases))
	}
	rel := res.Releases[0]
	if rel.Title != "Demo Album" || rel.Artist != "Artist One" || rel.Date != "2024" {
		t.Fatalf("unexpected release metadata: %+v", rel)
	}
	if len(rel.Tracks) != 2 || rel.Tracks[0].Title != "Opening" || rel.Tracks[1].Artist != "Guest" {
		t.Fatalf("unexpected tracks: %+v", rel.Tracks)
	}

	// Fetch cover once from HTTP, second time from local cache.
	coverPath, mime, err := client.FetchCover(context.Background(), "testdisc123", "rel-1", false)
	if err != nil {
		t.Fatalf("FetchCover: %v", err)
	}
	if mime != "image/png" {
		t.Fatalf("expected image/png, got %s", mime)
	}
	gotBytes, err := os.ReadFile(coverPath)
	if err != nil || !bytes.Equal(gotBytes, pngBytes) {
		t.Fatalf("cached cover mismatch: err=%v len=%d", err, len(gotBytes))
	}

	_, _, err = client.FetchCover(context.Background(), "testdisc123", "rel-1", false)
	if err != nil {
		t.Fatalf("FetchCover cached: %v", err)
	}
	if coverCalls != 1 {
		t.Fatalf("expected 1 HTTP cover fetch due to caching, got %d", coverCalls)
	}

	// Verify 404 returns ErrDiscNotFound.
	_, err = client.LookupDisc(context.Background(), "missing", 1)
	if !errors.Is(err, ErrDiscNotFound) {
		t.Fatalf("expected ErrDiscNotFound, got %v", err)
	}
}

func TestMetadataClientRetries503SendsTOCAndCachesOnDisk(t *testing.T) {
	var attempts atomic.Int32
	var seenTOC string

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenTOC = r.URL.Query().Get("toc")
		n := attempts.Add(1)
		if n <= 2 {
			http.Error(w, "rate limited", http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{
			"id": "retrydisc",
			"releases": [{
				"id": "rel-retry",
				"title": "Reliable Album",
				"date": "2025",
				"artist-credit": [{"name": "Reliable Band", "joinphrase": ""}],
				"media": [{
					"track-count": 2,
					"discs": [{"id": "retrydisc"}],
					"tracks": [
						{"position": 1, "title": "Track A"},
						{"position": 2, "title": "Track B"}
					]
				}]
			}]
		}`))
	}))
	defer srv.Close()

	client := NewMetadataClientWithURLs(t.TempDir(), srv.URL, srv.URL, srv.Client())
	client.retryDelays = []time.Duration{5 * time.Millisecond, 5 * time.Millisecond, 5 * time.Millisecond}

	toc := &TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	}

	res, err := client.LookupDiscWithTOC(context.Background(), "retrydisc", 2, toc, false)
	if err != nil {
		t.Fatalf("LookupDiscWithTOC failed after retries: %v", err)
	}
	if attempts.Load() != 3 {
		t.Fatalf("expected 3 HTTP attempts (2x 503 + 1x 200), got %d", attempts.Load())
	}
	if seenTOC != "1 2 450 150 300" && seenTOC != "1+2+450+150+300" {
		t.Fatalf("unexpected toc query param: %q", seenTOC)
	}
	if res.Releases[0].Title != "Reliable Album" {
		t.Fatalf("unexpected release: %+v", res.Releases[0])
	}

	// Second call without forceRefresh should hit disk cache with 0 additional HTTP requests.
	cached, err := client.LookupDiscWithTOC(context.Background(), "retrydisc", 2, toc, false)
	if err != nil {
		t.Fatalf("cached LookupDiscWithTOC: %v", err)
	}
	if attempts.Load() != 3 || cached.Releases[0].Title != "Reliable Album" {
		t.Fatalf("expected cached hit with 3 total attempts, got %d", attempts.Load())
	}

	// forceRefresh=true should issue a fresh HTTP request.
	_, err = client.LookupDiscWithTOC(context.Background(), "retrydisc", 2, toc, true)
	if err != nil {
		t.Fatalf("forceRefresh LookupDiscWithTOC: %v", err)
	}
	if attempts.Load() != 4 {
		t.Fatalf("expected 4 total attempts after forceRefresh, got %d", attempts.Load())
	}
}

func TestMetadataClientRejectsMismatchedFuzzyTOC(t *testing.T) {
	// 4 tracks, each 180s (13500 sectors = 180000ms).
	toc := &TOC{
		FirstTrack: 1,
		LastTrack:  4,
		LeadoutLBA: 54000,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 13500, IsAudio: true},
			{Number: 2, StartLBA: 13500, EndLBA: 27000, IsAudio: true},
			{Number: 3, StartLBA: 27000, EndLBA: 40500, IsAudio: true},
			{Number: 4, StartLBA: 40500, EndLBA: 54000, IsAudio: true},
		},
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		// Simulated MusicBrainz fuzzy TOC response: top-level "id" absent, no matching disc ID in media[].discs,
		// same track count (4) but track durations differ by 20-60s (completely different album).
		_, _ = w.Write([]byte(`{
			"releases": [{
				"id": "wrong-album-1",
				"title": "Unrelated Compilation",
				"date": "2010",
				"artist-credit": [{"name": "Various Artists", "joinphrase": ""}],
				"media": [{
					"track-count": 4,
					"discs": [{"id": "other-disc-id"}],
					"tracks": [
						{"position": 1, "title": "Wrong 1", "length": 140000},
						{"position": 2, "title": "Wrong 2", "length": 240000},
						{"position": 3, "title": "Wrong 3", "length": 120000},
						{"position": 4, "title": "Wrong 4", "length": 210000}
					]
				}]
			}]
		}`))
	}))
	defer srv.Close()

	cacheDir := t.TempDir()
	client := NewMetadataClientWithURLs(cacheDir, srv.URL, srv.URL, srv.Client())
	_, err := client.LookupDiscWithTOC(context.Background(), "unknowndisc4", 4, toc, false)
	if !errors.Is(err, ErrDiscNotFound) {
		t.Fatalf("expected ErrDiscNotFound for mismatched fuzzy TOC, got %v", err)
	}
	if _, statErr := os.Stat(filepath.Join(cacheDir, "unknowndisc4.json")); !os.IsNotExist(statErr) {
		t.Fatalf("expected bogus fuzzy result not to be cached, statErr=%v", statErr)
	}
}

func TestMetadataClientAcceptsCloseFuzzyTOCAndPrefersExactMatch(t *testing.T) {
	// 4 tracks: 180s, 200s, 210s, 190s.
	toc4 := &TOC{
		FirstTrack: 1,
		LastTrack:  4,
		LeadoutLBA: 58500,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 13500, IsAudio: true},
			{Number: 2, StartLBA: 13500, EndLBA: 28500, IsAudio: true},
			{Number: 3, StartLBA: 28500, EndLBA: 44250, IsAudio: true},
			{Number: 4, StartLBA: 44250, EndLBA: 58500, IsAudio: true},
		},
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/discid/fuzzy4":
			_, _ = w.Write([]byte(`{
				"releases": [
					{
						"id": "fuzzy-further",
						"title": "Close Enough Press",
						"date": "2018",
						"artist-credit": [{"name": "Band A", "joinphrase": ""}],
						"media": [{
							"track-count": 4,
							"tracks": [
								{"position": 1, "title": "Track One B", "recording": {"title": "Track One B", "length": 182000}},
								{"position": 2, "title": "Track Two B", "recording": {"title": "Track Two B", "length": 202000}},
								{"position": 3, "title": "Track Three B", "recording": {"title": "Track Three B", "length": 212000}},
								{"position": 4, "title": "Track Four B", "recording": {"title": "Track Four B", "length": 192000}}
							]
						}]
					},
					{
						"id": "wrong-track-count",
						"title": "Double Disc Wrong Count",
						"date": "2018",
						"artist-credit": [{"name": "Other Band", "joinphrase": ""}],
						"media": [{
							"track-count": 2,
							"tracks": [
								{"position": 1, "title": "X", "length": 180000},
								{"position": 2, "title": "Y", "length": 200000}
							]
						}]
					},
					{
						"id": "fuzzy-closest",
						"title": "Exactish Fuzzy Album",
						"date": "2019",
						"artist-credit": [{"name": "Band A", "joinphrase": ""}],
						"media": [{
							"track-count": 4,
							"tracks": [
								{"position": 1, "title": "Opening", "length": 180500},
								{"position": 2, "title": "Middle", "length": 200000},
								{"position": 3, "title": "Bridge", "length": 210200},
								{"position": 4, "title": "Ending", "length": 189800}
							]
						}]
					},
					{
						"id": "exact-match-last-in-json",
						"title": "True Exact Match",
						"date": "2020",
						"artist-credit": [{"name": "True Artist", "joinphrase": ""}],
						"media": [{
							"track-count": 4,
							"discs": [{"id": "fuzzy4"}],
							"tracks": [
								{"position": 1, "title": "Real 1"},
								{"position": 2, "title": "Real 2"},
								{"position": 3, "title": "Real 3"},
								{"position": 4, "title": "Real 4"}
							]
						}]
					}
				]
			}`))
		case "/discid/fuzzy2":
			_, _ = w.Write([]byte(`{
				"releases": [{
					"id": "rel-two-track-fuzzy",
					"title": "Two Track Guess",
					"date": "2021",
					"artist-credit": [{"name": "Guess", "joinphrase": ""}],
					"media": [{
						"track-count": 2,
						"tracks": [
							{"position": 1, "title": "G1", "length": 180000},
							{"position": 2, "title": "G2", "length": 200000}
						]
					}]
				}]
			}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	client := NewMetadataClientWithURLs(t.TempDir(), srv.URL, srv.URL, srv.Client())
	res, err := client.LookupDiscWithTOC(context.Background(), "fuzzy4", 4, toc4, false)
	if err != nil {
		t.Fatalf("LookupDiscWithTOC fuzzy4: %v", err)
	}
	if len(res.Releases) != 3 {
		t.Fatalf("expected 3 valid releases (excluding wrong-track-count), got %d: %+v", len(res.Releases), res.Releases)
	}
	if res.Releases[0].ID != "exact-match-last-in-json" {
		t.Fatalf("expected exact match sorted first, got %s", res.Releases[0].ID)
	}
	if res.Releases[1].ID != "fuzzy-closest" || res.Releases[2].ID != "fuzzy-further" {
		t.Fatalf("expected closer fuzzy release before further fuzzy release, got %s then %s", res.Releases[1].ID, res.Releases[2].ID)
	}

	// Fuzzy match for < 3 tracks without exact DiscID must be rejected.
	toc2 := &TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 28500,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 13500, IsAudio: true},
			{Number: 2, StartLBA: 13500, EndLBA: 28500, IsAudio: true},
		},
	}
	_, err = client.LookupDiscWithTOC(context.Background(), "fuzzy2", 2, toc2, false)
	if !errors.Is(err, ErrDiscNotFound) {
		t.Fatalf("expected ErrDiscNotFound for 2-track fuzzy TOC without exact DiscID, got %v", err)
	}
}

func TestMetadataClientInvalidatesLegacyCacheAndClearsCache(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		http.NotFound(w, r)
	}))
	defer srv.Close()

	cacheDir := t.TempDir()
	discID := "legacydisc1"
	// Write a legacy version-0 cached response (no CacheVersion).
	legacyJSON := `{"DiscID":"legacydisc1","Releases":[{"ID":"bogus","Title":"Wrong Legacy Album","Artist":"Nobody","Tracks":[{"Number":1,"Title":"Bad"}]}]}`
	if err := os.WriteFile(filepath.Join(cacheDir, discID+".json"), []byte(legacyJSON), 0o644); err != nil {
		t.Fatalf("write legacy cache: %v", err)
	}
	coverPath := filepath.Join(cacheDir, discID+".jpg")
	if err := os.WriteFile(coverPath, []byte("fakeimg"), 0o644); err != nil {
		t.Fatalf("write cover: %v", err)
	}

	client := NewMetadataClientWithURLs(cacheDir, srv.URL, srv.URL, srv.Client())
	_, err := client.LookupDiscWithTOC(context.Background(), discID, 1, nil, false)
	if !errors.Is(err, ErrDiscNotFound) {
		t.Fatalf("expected legacy cache to be invalidated and 404 returned, got %v", err)
	}
	if hits.Load() != 1 {
		t.Fatalf("expected HTTP lookup after invalidating legacy cache, got %d hits", hits.Load())
	}

	client.ClearMetadataCache(discID)
	if _, err := os.Stat(filepath.Join(cacheDir, discID+".json")); !os.IsNotExist(err) {
		t.Fatalf("expected metadata JSON cache removed, got %v", err)
	}
	if _, err := os.Stat(coverPath); !os.IsNotExist(err) {
		t.Fatalf("expected cover cache removed, got %v", err)
	}
}
