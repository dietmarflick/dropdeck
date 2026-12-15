package cd

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
)

func TestServiceSettingsPlaybackAndEject(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		if strings.HasPrefix(tr.SHA256, "cd:") {
			return "cdda://" + strings.TrimPrefix(tr.SHA256, "cd:")
		}
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()

	toc := TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	}
	drive := NewMockDrive("/dev/mock0", toc)

	// Return 404 from MusicBrainz so fallback Track 1 / Track 2 naming is tested.
	mbSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	defer mbSrv.Close()

	meta := NewMetadataClientWithURLs(filepath.Join(dir, "cd_cache"), mbSrv.URL, mbSrv.URL, mbSrv.Client())
	cfg := config.Config{
		DataDir:         dir,
		FFmpegPath:      "ffmpeg",
		CDDevice:        "auto",
		CDImportFormat:  "opus",
		CDImportBitrate: 160,
		CDImportTag:     "CD-Import",
	}

	svc := NewService(store, libSvc, pm, cfg, drive, meta)
	defer svc.Close()

	// Wait briefly for initial async MusicBrainz 404 lookup to finish.
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if svc.State().MetadataStatus == "not_found" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	st := svc.State()
	if !st.DriveAvailable || !st.DiscPresent || len(st.Tracks) != 2 {
		t.Fatalf("unexpected CD state: %+v", st)
	}
	if st.Tracks[0].Title != "Track 1" || st.Tracks[1].Title != "Track 2" {
		t.Fatalf("expected fallback Track <N> names, got %+v", st.Tracks)
	}

	// Update settings and confirm SQLite persistence across reload.
	updated, err := svc.UpdateSettings(context.Background(), ImportSettings{
		Format:      "mp3",
		BitrateKbps: 256,
		Tag:         "My-CD-Rip",
		Device:      "auto",
	})
	if err != nil {
		t.Fatalf("UpdateSettings: %v", err)
	}
	if updated.Format != "mp3" || updated.BitrateKbps != 256 || updated.Tag != "My-CD-Rip" {
		t.Fatalf("unexpected updated settings: %+v", updated)
	}
	reloaded := loadPersistedSettings(context.Background(), store, ImportSettings{Format: "opus", BitrateKbps: 160, Tag: "CD-Import", Device: "auto"})
	if reloaded != updated {
		t.Fatalf("settings not persisted: got %+v, want %+v", reloaded, updated)
	}

	// Direct CD playback from track 2.
	pState, err := svc.PlayTrack(2)
	if err != nil {
		t.Fatalf("PlayTrack: %v", err)
	}
	if pState.Status != player.StatusPlaying || pState.CurrentTrack == nil || pState.CurrentTrack.TrackNumber != 2 {
		t.Fatalf("unexpected player state during CD play: %+v", pState)
	}

	// Eject stops CD playback and clears disc state.
	if err := svc.Eject(); err != nil {
		t.Fatalf("Eject: %v", err)
	}
	if svc.State().DiscPresent {
		t.Fatal("expected DiscPresent=false after Eject")
	}
	if pm.State().Status != player.StatusStopped {
		t.Fatalf("expected player stopped after eject, got %s", pm.State().Status)
	}
}

func TestServiceImportEndToEndWithFFmpeg(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg not installed on host; skipping live transcode integration test")
	}

	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()
	if _, err := store.CreateUser(context.Background(), "alice", ""); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}

	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()

	// 2 short 1-second tracks (75 sectors each).
	toc := TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 150,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 75, IsAudio: true},
			{Number: 2, StartLBA: 75, EndLBA: 150, IsAudio: true},
		},
	}
	discID, err := ComputeDiscID(toc)
	if err != nil {
		t.Fatalf("ComputeDiscID: %v", err)
	}
	pngBytes := makeTinyPNG(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/ws/2/discid/" + discID:
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"id": "` + discID + `",
				"releases": [{
					"id": "rel-xyz",
					"title": "Synth Test",
					"date": "2025",
					"artist-credit": [{"name": "Test Band", "joinphrase": ""}],
					"media": [{
						"track-count": 2,
						"discs": [{"id": "` + discID + `"}],
						"tracks": [
							{"position": 1, "title": "Zeta Wave"},
							{"position": 2, "title": "Alpha Wave"}
						]
					}]
				}]
			}`))
		case "/caa/release/rel-xyz/front-500":
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write(pngBytes)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	drive := NewMockDrive("/dev/mock0", toc)
	meta := NewMetadataClientWithURLs(filepath.Join(dir, "cd_cache"), srv.URL+"/ws/2", srv.URL+"/caa", srv.Client())
	cfg := config.Config{
		DataDir:         dir,
		FFmpegPath:      "ffmpeg",
		CDDevice:        "auto",
		CDImportFormat:  "opus",
		CDImportBitrate: 160,
		CDImportTag:     "CD-Import",
	}

	svc := NewService(store, libSvc, pm, cfg, drive, meta)
	defer svc.Close()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		st := svc.State()
		if st.MetadataStatus == "found" && st.HasCover {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st := svc.State(); st.MetadataStatus != "found" || !st.HasCover {
		t.Fatalf("expected metadata and cover found, got %+v", st)
	}

	customTag := "CD-Import"
	_, err = svc.StartImport(ImportRequest{
		TrackNumbers: []int{1, 2},
		Tag:          &customTag,
	}, "alice")
	if err != nil {
		t.Fatalf("StartImport: %v", err)
	}

	deadline = time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		job := svc.State().ImportJob
		if job != nil && !job.Active {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}

	finalState := svc.State()
	if finalState.ImportJob == nil || finalState.ImportJob.Active || finalState.ImportJob.Error != "" {
		t.Fatalf("unexpected import result: %+v", finalState.ImportJob)
	}
	if len(finalState.ImportJob.ImportedSHA256s) != 2 {
		t.Fatalf("expected 2 imported tracks, got %+v", finalState.ImportJob.ImportedSHA256s)
	}

	// Verify searching by the metadata tag finds both imported tracks.
	sr, err := store.Search(context.Background(), "alice", "CD-Import", "", "", "")
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(sr.Tracks) != 2 {
		t.Fatalf("expected 2 tracks matching tag 'CD-Import', got %d", len(sr.Tracks))
	}
	for _, tr := range sr.Tracks {
		if tr.Ext != ".opus" || tr.Comment != "CD-Import" || tr.AlbumArtist != "Test Band" || tr.TrackNumber <= 0 {
			t.Fatalf("unexpected imported track fields: %+v", tr)
		}
		if _, mime, err := libSvc.GetCoverPath(context.Background(), tr.SHA256); err != nil || mime != "image/png" {
			t.Fatalf("expected cached cover art for %s: mime=%q err=%v", tr.SHA256, mime, err)
		}
	}

	// Verify album tracks stay in CD track order (1: Zeta Wave, 2: Alpha Wave), not alphabetical.
	albums, err := store.ListAlbums(context.Background(), "")
	if err != nil {
		t.Fatalf("ListAlbums: %v", err)
	}
	if len(albums) != 1 || len(albums[0].Tracks) != 2 {
		t.Fatalf("expected 1 album with 2 tracks, got %+v", albums)
	}
	if albums[0].Tracks[0].TrackNumber != 1 || albums[0].Tracks[0].Title != "Zeta Wave" ||
		albums[0].Tracks[1].TrackNumber != 2 || albums[0].Tracks[1].Title != "Alpha Wave" {
		t.Fatalf("album track order broken: %+v", albums[0].Tracks)
	}
}

func TestServiceResetMetadataRestoresDefaultTrackNamesAndClearsCache(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()

	toc := TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	}
	discID, err := ComputeDiscID(toc)
	if err != nil {
		t.Fatalf("ComputeDiscID: %v", err)
	}
	pngBytes := makeTinyPNG(t)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/ws/2/discid/" + discID:
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"id": "` + discID + `",
				"releases": [{
					"id": "rel-wrong",
					"title": "Wrong Matched Album",
					"date": "2020",
					"artist-credit": [{"name": "Wrong Artist", "joinphrase": ""}],
					"media": [{
						"track-count": 2,
						"discs": [{"id": "` + discID + `"}],
						"tracks": [
							{"position": 1, "title": "Bogus One"},
							{"position": 2, "title": "Bogus Two"}
						]
					}]
				}]
			}`))
		case "/caa/release/rel-wrong/front-500":
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write(pngBytes)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	cacheDir := filepath.Join(dir, "cd_cache")
	meta := NewMetadataClientWithURLs(cacheDir, srv.URL+"/ws/2", srv.URL+"/caa", srv.Client())
	svc := NewService(store, libSvc, pm, config.Config{DataDir: dir, FFmpegPath: "ffmpeg"}, NewMockDrive("/dev/mock0", toc), meta)
	defer svc.Close()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		st := svc.State()
		if st.MetadataStatus == "found" && st.HasCover {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st := svc.State(); st.Album != "Wrong Matched Album" || !st.HasCover {
		t.Fatalf("expected initial matched state with cover, got %+v", st)
	}

	resetState, err := svc.ResetMetadata()
	if err != nil {
		t.Fatalf("ResetMetadata: %v", err)
	}
	if resetState.MetadataStatus != "not_found" || resetState.Album != "" || resetState.Artist != "" ||
		resetState.Year != "" || resetState.SelectedReleaseID != "" || resetState.HasCover || len(resetState.Releases) != 0 {
		t.Fatalf("expected cleared release metadata after reset, got %+v", resetState)
	}
	if len(resetState.Tracks) != 2 || resetState.Tracks[0].Title != "Track 1" || resetState.Tracks[0].Artist != "" ||
		resetState.Tracks[1].Title != "Track 2" || resetState.Tracks[1].Artist != "" {
		t.Fatalf("expected default Track 1 / Track 2 after reset, got %+v", resetState.Tracks)
	}
	if _, err := os.Stat(filepath.Join(cacheDir, discID+".json")); !os.IsNotExist(err) {
		t.Fatalf("expected metadata cache file removed after reset, got %v", err)
	}
	if _, _, hasCover := meta.CachedCover(discID); hasCover {
		t.Fatal("expected cover cache cleared after reset")
	}
}
