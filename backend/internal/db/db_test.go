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
