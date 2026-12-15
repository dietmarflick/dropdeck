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
