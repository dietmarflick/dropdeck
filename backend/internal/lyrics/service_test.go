package lyrics_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/lyrics"
)

func setupTestStoreAndTrack(t *testing.T, tr db.Track) (*db.Store, db.Track) {
	t.Helper()
	store, err := db.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("db.Open: %v", err)
	}
	t.Cleanup(func() { store.Close() })

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	if tr.UploadedBy == "" {
		tr.UploadedBy = "alice"
	}
	if tr.Ext == "" {
		tr.Ext = ".flac"
	}
	if tr.OriginalFilename == "" {
		tr.OriginalFilename = "song.flac"
	}
	stored, err := store.InsertTrack(ctx, tr)
	if err != nil {
		t.Fatalf("InsertTrack: %v", err)
	}
	return store, stored
}

func TestGetOrFetchExactMatchAndCaching(t *testing.T) {
	var hits atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if r.URL.Path != "/api/get" {
			t.Fatalf("unexpected path: %s", r.URL.Path)
		}
		if r.Header.Get("User-Agent") == "" {
			t.Fatalf("expected User-Agent header")
		}
		q := r.URL.Query()
		if q.Get("track_name") != "Hyperballad" || q.Get("artist_name") != "Björk" || q.Get("duration") != "321" {
			t.Fatalf("unexpected query params: %v", q)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"syncedLyrics": "[00:12.34] We live on a mountain",
			"plainLyrics":  "We live on a mountain",
			"instrumental": false,
		})
	}))
	defer srv.Close()

	store, track := setupTestStoreAndTrack(t, db.Track{
		SHA256:     "1111111111111111111111111111111111111111111111111111111111111111",
		Title:      "Hyperballad",
		Artist:     "Björk",
		Album:      "Post",
		DurationMs: 321000,
	})

	svc := lyrics.NewService(store, srv.URL, nil, srv.Client())
	svc.SetMinInterval(0)
	defer svc.Close()

	ctx := context.Background()
	res, err := svc.GetOrFetch(ctx, track, false)
	if err != nil {
		t.Fatalf("GetOrFetch 1: %v", err)
	}
	if res.Status != "found" || res.SyncedLyrics != "[00:12.34] We live on a mountain" || res.PlainLyrics != "We live on a mountain" {
		t.Fatalf("unexpected lyrics: %+v", res)
	}

	// Second call should hit SQLite cache without contacting upstream.
	res2, err := svc.GetOrFetch(ctx, track, false)
	if err != nil {
		t.Fatalf("GetOrFetch 2: %v", err)
	}
	if res2.SyncedLyrics != res.SyncedLyrics {
		t.Fatalf("cached mismatch: %+v", res2)
	}
	if hits.Load() != 1 {
		t.Fatalf("expected 1 upstream hit, got %d", hits.Load())
	}

	// forceRefresh should contact upstream again.
	if _, err := svc.GetOrFetch(ctx, track, true); err != nil {
		t.Fatalf("GetOrFetch refresh: %v", err)
	}
	if hits.Load() != 2 {
		t.Fatalf("expected 2 upstream hits after refresh, got %d", hits.Load())
	}
}

func TestGetOrFetchSearchFallbackByDuration(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/get":
			w.WriteHeader(http.StatusNotFound)
		case "/api/search":
			_ = json.NewEncoder(w).Encode([]map[string]any{
				{
					"trackName":    "Song",
					"artistName":   "Artist",
					"duration":     300.0,
					"syncedLyrics": "[00:01.00] Wrong duration",
				},
				{
					"trackName":    "Song",
					"artistName":   "Artist",
					"duration":     181.0,
					"syncedLyrics": "[00:01.00] Best match",
					"plainLyrics":  "Best match",
				},
			})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()

	store, track := setupTestStoreAndTrack(t, db.Track{
		SHA256:     "2222222222222222222222222222222222222222222222222222222222222222",
		Title:      "Song",
		Artist:     "Artist",
		Album:      "Unknown Album",
		DurationMs: 180000,
	})

	svc := lyrics.NewService(store, srv.URL, nil, srv.Client())
	defer svc.Close()

	res, err := svc.GetOrFetch(context.Background(), track, false)
	if err != nil {
		t.Fatalf("GetOrFetch: %v", err)
	}
	if res.Status != "found" || res.SyncedLyrics != "[00:01.00] Best match" {
		t.Fatalf("expected duration-matched candidate, got %+v", res)
	}
}

func TestGetOrFetchInstrumentalAndRateLimitRetry(t *testing.T) {
	var call atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := call.Add(1)
		if n == 1 {
			w.Header().Set("Retry-After", "1")
			w.WriteHeader(http.StatusTooManyRequests)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"instrumental": true,
		})
	}))
	defer srv.Close()

	store, track := setupTestStoreAndTrack(t, db.Track{
		SHA256:     "3333333333333333333333333333333333333333333333333333333333333333",
		Title:      "Orion",
		Artist:     "Metallica",
		Album:      "Master of Puppets",
		DurationMs: 500000,
	})

	svc := lyrics.NewService(store, srv.URL, nil, srv.Client())
	defer svc.Close()

	ctx := context.Background()
	resErr, err := svc.GetOrFetch(ctx, track, false)
	if err == nil {
		t.Fatalf("expected rate limit error on first attempt")
	}
	if resErr.Status != "error" {
		t.Fatalf("expected status 'error', got %q", resErr.Status)
	}

	// Subsequent call without forceRefresh should retry because cached status is "error".
	resInst, err := svc.GetOrFetch(ctx, track, false)
	if err != nil {
		t.Fatalf("expected retry to succeed, got %v", err)
	}
	if resInst.Status != "instrumental" || !resInst.Instrumental {
		t.Fatalf("expected instrumental status, got %+v", resInst)
	}
}

func TestEnqueueTrackBackgroundFetch(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewEncoder(w).Encode(map[string]any{
			"syncedLyrics": "[00:05.00] Async line",
			"plainLyrics":  "Async line",
		})
	}))
	defer srv.Close()

	store, track := setupTestStoreAndTrack(t, db.Track{
		SHA256:     "4444444444444444444444444444444444444444444444444444444444444444",
		Title:      "Async",
		Artist:     "Worker",
		Album:      "Queue",
		DurationMs: 120000,
	})

	svc := lyrics.NewService(store, srv.URL, nil, srv.Client())
	svc.SetMinInterval(0)
	defer svc.Close()

	svc.EnqueueTrack(track)

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if got, err := store.GetTrackLyrics(context.Background(), track.SHA256); err == nil && got.Status == "found" {
			if got.SyncedLyrics != "[00:05.00] Async line" {
				t.Fatalf("unexpected synced lyrics: %q", got.SyncedLyrics)
			}
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for background lyrics fetch")
}
