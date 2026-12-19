package db_test

import (
	"context"
	"errors"
	"path/filepath"
	"testing"

	"github.com/dropdeck/backend/internal/db"
)

func strPtr(s string) *string { return &s }

func TestRekeyAndUpdateTrack(t *testing.T) {
	store, err := db.Open(filepath.Join(t.TempDir(), "meta.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if _, err := store.InsertTrack(ctx, db.Track{
		SHA256:           "oldsha111",
		Ext:              ".wav",
		OriginalFilename: "song.wav",
		Title:            "Old Title",
		Artist:           "Old Artist",
		Album:            "Old Album",
		UploadedBy:       "alice",
	}); err != nil {
		t.Fatalf("insert track: %v", err)
	}
	if err := store.SetTrackStar(ctx, "alice", "oldsha111", true); err != nil {
		t.Fatalf("star track: %v", err)
	}
	if _, err := store.AddHiddenItem(ctx, "alice", db.HiddenItem{Kind: "track", SHA256: "oldsha111"}); err != nil {
		t.Fatalf("hide track: %v", err)
	}
	if err := store.UpsertTrackLyrics(ctx, db.TrackLyrics{
		TrackSHA256: "oldsha111",
		PlainLyrics: "hello world",
		Status:      "found",
	}); err != nil {
		t.Fatalf("upsert lyrics: %v", err)
	}

	// Re-key and update metadata.
	updated, err := store.RekeyAndUpdateTrack(ctx, "oldsha111", "newsha222", 1234, db.TrackMetadataUpdate{
		Title:       strPtr("New Title"),
		Artist:      strPtr("  "), // falls back to Unknown Artist
		Album:       strPtr("New Album"),
		AlbumArtist: strPtr("New AA"),
	})
	if err != nil {
		t.Fatalf("rekey: %v", err)
	}
	if updated.SHA256 != "newsha222" || updated.Title != "New Title" || updated.Artist != "Unknown Artist" || updated.Album != "New Album" || updated.AlbumArtist != "New AA" || updated.FileSize != 1234 {
		t.Fatalf("unexpected updated track: %+v", updated)
	}
	if len(updated.Uploaders) != 1 || updated.Uploaders[0] != "alice" {
		t.Fatalf("expected uploaders preserved, got %+v", updated.Uploaders)
	}

	// Old track gone.
	if _, err := store.GetTrack(ctx, "oldsha111"); !errors.Is(err, db.ErrNotFound) {
		t.Fatalf("expected old track not found, got %v", err)
	}

	// Star moved.
	starred, err := store.ListStarredTracks(ctx, "alice")
	if err != nil || len(starred) != 1 || starred[0].SHA256 != "newsha222" {
		t.Fatalf("expected star moved to newsha222, got %+v err=%v", starred, err)
	}

	// Hidden rule moved.
	hidden, err := store.ListHiddenItems(ctx, "alice")
	if err != nil || len(hidden) != 1 || hidden[0].SHA256 != "newsha222" || hidden[0].Label != "New Title" {
		t.Fatalf("expected hidden rule moved to newsha222, got %+v err=%v", hidden, err)
	}

	// Lyrics moved.
	lyrics, err := store.GetTrackLyrics(ctx, "newsha222")
	if err != nil || lyrics.PlainLyrics != "hello world" {
		t.Fatalf("expected lyrics moved, got %+v err=%v", lyrics, err)
	}

	// FTS updated.
	sr, err := store.SearchWithOptions(ctx, "alice", "New", "", "", "", true)
	if err != nil || len(sr.Tracks) != 1 || sr.Tracks[0].SHA256 != "newsha222" {
		t.Fatalf("expected FTS updated, got %+v err=%v", sr.Tracks, err)
	}

	// Conflict detection.
	if _, err := store.InsertTrack(ctx, db.Track{
		SHA256:           "other333",
		Ext:              ".wav",
		OriginalFilename: "other.wav",
		Title:            "Other",
		Artist:           "Other",
		Album:            "Other",
		UploadedBy:       "alice",
	}); err != nil {
		t.Fatalf("insert other: %v", err)
	}
	if _, err := store.RekeyAndUpdateTrack(ctx, "newsha222", "other333", 100, db.TrackMetadataUpdate{Title: strPtr("Clash")}); !errors.Is(err, db.ErrConflict) {
		t.Fatalf("expected ErrConflict, got %v", err)
	}
}
