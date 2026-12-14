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
	"testing"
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
