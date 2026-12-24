package db_test

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"

	"github.com/dropdeck/backend/internal/db"
	_ "modernc.org/sqlite"
)

func TestMigrateLegacyFTSAddsCommentSearch(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "legacy.db")

	// Create a legacy database without comment column or comment in tracks_fts.
	raw, err := sql.Open("sqlite", dbPath)
	if err != nil {
		t.Fatalf("open legacy sqlite: %v", err)
	}
	legacySchema := `
CREATE TABLE users (
	username TEXT PRIMARY KEY,
	password_hash TEXT NOT NULL DEFAULT '',
	created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE tracks (
	sha256 TEXT PRIMARY KEY,
	ext TEXT NOT NULL,
	original_filename TEXT NOT NULL,
	title TEXT NOT NULL,
	artist TEXT NOT NULL,
	album TEXT NOT NULL,
	track_number INTEGER NOT NULL DEFAULT 0,
	duration_ms INTEGER NOT NULL DEFAULT 0,
	file_size INTEGER NOT NULL DEFAULT 0,
	uploaded_by TEXT NOT NULL REFERENCES users(username),
	uploaded_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE VIRTUAL TABLE tracks_fts USING fts5(
	sha256 UNINDEXED, title, artist, album, original_filename,
	content='tracks', content_rowid='rowid'
);
INSERT INTO users(username) VALUES ('alice');
INSERT INTO tracks(sha256, ext, original_filename, title, artist, album, uploaded_by)
VALUES ('deadbeef', '.mp3', 'old.mp3', 'Old Song', 'Old Artist', 'Old Album', 'alice');
`
	if _, err := raw.Exec(legacySchema); err != nil {
		raw.Close()
		t.Fatalf("exec legacy schema: %v", err)
	}
	raw.Close()

	// Opening via db.Open should migrate cleanly and rebuild tracks_fts with comment.
	store, err := db.Open(dbPath)
	if err != nil {
		t.Fatalf("db.Open migration: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	_, err = store.InsertTrack(ctx, db.Track{
		SHA256:           "cafebabe",
		Ext:              ".opus",
		OriginalFilename: "01 - Track 1.opus",
		Title:            "Track 1",
		Artist:           "Manual Artist",
		Album:            "Manual Album",
		Comment:          "CD-Import",
		TrackNumber:      1,
		DurationMs:       180000,
		FileSize:         2000000,
		UploadedBy:       "alice",
	})
	if err != nil {
		t.Fatalf("InsertTrack: %v", err)
	}

	sr, err := store.Search(ctx, "alice", "CD-Import", "", "", "")
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(sr.Tracks) != 1 || sr.Tracks[0].SHA256 != "cafebabe" {
		t.Fatalf("expected search for 'CD-Import' to find cafebabe, got %+v", sr.Tracks)
	}

	// Old track should still be searchable too.
	srOld, err := store.Search(ctx, "alice", "Old", "", "", "")
	if err != nil {
		t.Fatalf("Search old: %v", err)
	}
	if len(srOld.Tracks) != 1 || srOld.Tracks[0].SHA256 != "deadbeef" {
		t.Fatalf("expected migrated FTS rebuild to index legacy track, got %+v", srOld.Tracks)
	}
}

func TestTrackLyricsCRUDAndCascade(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "lyrics.db")
	store, err := db.Open(dbPath)
	if err != nil {
		t.Fatalf("db.Open: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	_, err = store.InsertTrack(ctx, db.Track{
		SHA256:           "abc123",
		Ext:              ".flac",
		OriginalFilename: "song.flac",
		Title:            "Song",
		Artist:           "Artist",
		Album:            "Album",
		DurationMs:       200000,
		FileSize:         1024,
		UploadedBy:       "alice",
	})
	if err != nil {
		t.Fatalf("InsertTrack: %v", err)
	}

	if _, err := store.GetTrackLyrics(ctx, "abc123"); err != db.ErrNotFound {
		t.Fatalf("expected ErrNotFound before insert, got %v", err)
	}

	err = store.UpsertTrackLyrics(ctx, db.TrackLyrics{
		TrackSHA256:  "ABC123",
		SyncedLyrics: "[00:01.00] Hello",
		PlainLyrics:  "Hello",
		Source:       "lrclib",
		Status:       "found",
	})
	if err != nil {
		t.Fatalf("UpsertTrackLyrics insert: %v", err)
	}

	got, err := store.GetTrackLyrics(ctx, "abc123")
	if err != nil {
		t.Fatalf("GetTrackLyrics: %v", err)
	}
	if got.SyncedLyrics != "[00:01.00] Hello" || got.Status != "found" || got.Instrumental {
		t.Fatalf("unexpected lyrics row: %+v", got)
	}

	// Update conflict path
	err = store.UpsertTrackLyrics(ctx, db.TrackLyrics{
		TrackSHA256:  "abc123",
		Instrumental: true,
		Source:       "lrclib",
		Status:       "instrumental",
	})
	if err != nil {
		t.Fatalf("UpsertTrackLyrics update: %v", err)
	}
	got, err = store.GetTrackLyrics(ctx, "abc123")
	if err != nil {
		t.Fatalf("GetTrackLyrics after update: %v", err)
	}
	if !got.Instrumental || got.Status != "instrumental" || got.SyncedLyrics != "" {
		t.Fatalf("unexpected updated lyrics row: %+v", got)
	}

	// WipeAllTracks should cascade delete track_lyrics.
	if _, err := store.WipeAllTracks(ctx); err != nil {
		t.Fatalf("WipeAllTracks: %v", err)
	}
	if _, err := store.GetTrackLyrics(ctx, "abc123"); err != db.ErrNotFound {
		t.Fatalf("expected cascade delete to remove lyrics, got %v", err)
	}
}

func TestRadioFavoritesCRUDAndIsolation(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "radio.db")
	store, err := db.Open(dbPath)
	if err != nil {
		t.Fatalf("db.Open: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("CreateUser alice: %v", err)
	}
	if _, err := store.CreateUser(ctx, "bob", ""); err != nil {
		t.Fatalf("CreateUser bob: %v", err)
	}

	empty, err := store.ListRadioFavorites(ctx, "alice")
	if err != nil {
		t.Fatalf("ListRadioFavorites empty: %v", err)
	}
	if empty == nil || len(empty) != 0 {
		t.Fatalf("expected empty non-nil slice, got %+v", empty)
	}

	s1 := db.RadioStation{
		StationUUID: "uuid-1",
		Name:        "Alpha FM",
		StreamURL:   "https://stream.example.com/alpha.mp3",
		Homepage:    "https://alpha.example.com",
		Favicon:     "https://alpha.example.com/icon.png",
		Country:     "Germany",
		CountryCode: "de",
		Tags:        "news,talk",
		Codec:       "MP3",
		Bitrate:     128,
	}
	s2 := db.RadioStation{
		StationUUID: "uuid-2",
		Name:        "Beta Jazz",
		StreamURL:   "https://stream.example.com/beta.aac",
		Country:     "Austria",
		CountryCode: "AT",
		Codec:       "AAC",
		Bitrate:     192,
	}

	if err := store.UpsertRadioFavorite(ctx, "alice", s1); err != nil {
		t.Fatalf("UpsertRadioFavorite s1: %v", err)
	}
	if err := store.UpsertRadioFavorite(ctx, "alice", s2); err != nil {
		t.Fatalf("UpsertRadioFavorite s2: %v", err)
	}
	if err := store.UpsertRadioFavorite(ctx, "bob", s1); err != nil {
		t.Fatalf("UpsertRadioFavorite bob: %v", err)
	}

	// Update s1 in-place for alice.
	s1Updated := s1
	s1Updated.Name = "Alpha FM HD"
	s1Updated.Bitrate = 320
	if err := store.UpsertRadioFavorite(ctx, "alice", s1Updated); err != nil {
		t.Fatalf("UpsertRadioFavorite update: %v", err)
	}

	gotAlice, err := store.ListRadioFavorites(ctx, "alice")
	if err != nil {
		t.Fatalf("ListRadioFavorites alice: %v", err)
	}
	if len(gotAlice) != 2 {
		t.Fatalf("expected 2 favorites for alice, got %d", len(gotAlice))
	}

	gotOne, err := store.GetRadioFavorite(ctx, "alice", "uuid-1")
	if err != nil {
		t.Fatalf("GetRadioFavorite: %v", err)
	}
	if gotOne.Name != "Alpha FM HD" || gotOne.Bitrate != 320 || gotOne.CountryCode != "DE" {
		t.Fatalf("unexpected updated station: %+v", gotOne)
	}

	foundAny, err := store.FindRadioFavoriteByUUID(ctx, "uuid-2")
	if err != nil {
		t.Fatalf("FindRadioFavoriteByUUID: %v", err)
	}
	if foundAny.Name != "Beta Jazz" {
		t.Fatalf("unexpected FindRadioFavoriteByUUID: %+v", foundAny)
	}

	deleted, err := store.DeleteRadioFavorite(ctx, "alice", "uuid-1")
	if err != nil || !deleted {
		t.Fatalf("DeleteRadioFavorite alice uuid-1: deleted=%v err=%v", deleted, err)
	}
	if _, err := store.GetRadioFavorite(ctx, "alice", "uuid-1"); err != db.ErrNotFound {
		t.Fatalf("expected ErrNotFound after delete, got %v", err)
	}

	// Bob's favourite must remain untouched.
	gotBob, err := store.ListRadioFavorites(ctx, "bob")
	if err != nil || len(gotBob) != 1 || gotBob[0].Name != "Alpha FM" {
		t.Fatalf("expected bob's favorite untouched, got %+v err=%v", gotBob, err)
	}
}

func TestUserPlayCountsAndMostPlayed(t *testing.T) {
	ctx := context.Background()
	store, err := db.Open(filepath.Join(t.TempDir(), "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create alice: %v", err)
	}
	if _, err := store.CreateUser(ctx, "bob", ""); err != nil {
		t.Fatalf("create bob: %v", err)
	}

	tracks := []db.Track{
		{SHA256: "aaa111", Ext: ".mp3", OriginalFilename: "a.mp3", Title: "Alpha", Artist: "Art", Album: "Alb", UploadedBy: "alice"},
		{SHA256: "bbb222", Ext: ".mp3", OriginalFilename: "b.mp3", Title: "Beta", Artist: "Art", Album: "Alb", UploadedBy: "alice"},
		{SHA256: "ccc333", Ext: ".mp3", OriginalFilename: "c.mp3", Title: "Gamma", Artist: "Art", Album: "Alb", UploadedBy: "alice"},
	}
	for _, tr := range tracks {
		if _, err := store.InsertTrack(ctx, tr); err != nil {
			t.Fatalf("insert %s: %v", tr.SHA256, err)
		}
	}

	// Alice plays Beta twice, Alpha once, Gamma never.
	if err := store.RecordUserTrackPlay(ctx, "alice", "aaa111"); err != nil {
		t.Fatalf("record play alpha: %v", err)
	}
	if err := store.RecordUserTrackPlay(ctx, "alice", "bbb222"); err != nil {
		t.Fatalf("record play beta 1: %v", err)
	}
	if err := store.RecordUserTrackPlay(ctx, "alice", "bbb222"); err != nil {
		t.Fatalf("record play beta 2: %v", err)
	}

	// Bob plays Gamma once.
	if err := store.RecordUserTrackPlay(ctx, "bob", "ccc333"); err != nil {
		t.Fatalf("record play gamma bob: %v", err)
	}

	aliceTop, err := store.ListMostPlayedTracks(ctx, "alice", 50)
	if err != nil {
		t.Fatalf("ListMostPlayedTracks alice: %v", err)
	}
	if len(aliceTop) != 2 {
		t.Fatalf("expected 2 played tracks for alice, got %d", len(aliceTop))
	}
	if aliceTop[0].SHA256 != "bbb222" || aliceTop[0].PlayCount != 2 {
		t.Fatalf("expected bbb222 with play_count=2 first, got %+v", aliceTop[0])
	}
	if aliceTop[1].SHA256 != "aaa111" || aliceTop[1].PlayCount != 1 {
		t.Fatalf("expected aaa111 with play_count=1 second, got %+v", aliceTop[1])
	}
	if aliceTop[0].LastPlayedAt == nil {
		t.Fatal("expected last_played_at populated for played track")
	}

	// Limit is respected.
	aliceLimited, err := store.ListMostPlayedTracks(ctx, "alice", 1)
	if err != nil || len(aliceLimited) != 1 || aliceLimited[0].SHA256 != "bbb222" {
		t.Fatalf("expected limit=1 to return [bbb222], got %+v err=%v", aliceLimited, err)
	}

	// Hidden tracks are excluded per user.
	if _, err := store.AddHiddenItem(ctx, "alice", db.HiddenItem{Kind: "track", SHA256: "bbb222"}); err != nil {
		t.Fatalf("hide bbb222: %v", err)
	}
	aliceAfterHide, err := store.ListMostPlayedTracks(ctx, "alice", 50)
	if err != nil || len(aliceAfterHide) != 1 || aliceAfterHide[0].SHA256 != "aaa111" {
		t.Fatalf("expected hidden track excluded, got %+v err=%v", aliceAfterHide, err)
	}

	// Bob's most played is isolated from Alice's.
	bobTop, err := store.ListMostPlayedTracks(ctx, "bob", 50)
	if err != nil || len(bobTop) != 1 || bobTop[0].SHA256 != "ccc333" || bobTop[0].PlayCount != 1 {
		t.Fatalf("expected bob [ccc333:1], got %+v err=%v", bobTop, err)
	}

	// Rekeying a track preserves user_play_counts.
	newTitle := "Alpha Remastered"
	if _, err := store.RekeyAndUpdateTrack(ctx, "aaa111", "aaa999", 1234, db.TrackMetadataUpdate{Title: &newTitle}); err != nil {
		t.Fatalf("RekeyAndUpdateTrack: %v", err)
	}
	aliceAfterRekey, err := store.ListMostPlayedTracks(ctx, "alice", 50)
	if err != nil || len(aliceAfterRekey) != 1 || aliceAfterRekey[0].SHA256 != "aaa999" || aliceAfterRekey[0].PlayCount != 1 {
		t.Fatalf("expected play count preserved on rekeyed track aaa999, got %+v err=%v", aliceAfterRekey, err)
	}
}
