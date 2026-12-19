package db_test

import (
	"context"
	"path/filepath"
	"testing"

	"github.com/dropdeck/backend/internal/db"
)

func TestHiddenItemsRulesAndIsolation(t *testing.T) {
	store, err := db.Open(filepath.Join(t.TempDir(), "hidden.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create alice: %v", err)
	}
	if _, err := store.CreateUser(ctx, "bob", ""); err != nil {
		t.Fatalf("create bob: %v", err)
	}

	insert := func(sha, title, artist, album, albumArtist string) {
		t.Helper()
		_, err := store.InsertTrack(ctx, db.Track{
			SHA256:           sha,
			Ext:              ".mp3",
			OriginalFilename: sha + ".mp3",
			Title:            title,
			Artist:           artist,
			Album:            album,
			AlbumArtist:      albumArtist,
			UploadedBy:       "alice",
		})
		if err != nil {
			t.Fatalf("insert %s: %v", sha, err)
		}
	}

	insert("aaa111", "Song One", "Artist One", "Album One", "")
	insert("bbb222", "Song Two", "Artist Two", "Shared Album", "Main AA")
	insert("ccc333", "Song Three", "Artist Three", "Shared Album", "")
	insert("ddd444", "Song Four", "Hidden Artist", "Other Album", "")

	// Star a track that alice will hide — stars must remain unaffected.
	if err := store.SetTrackStar(ctx, "alice", "aaa111", true); err != nil {
		t.Fatalf("star track: %v", err)
	}

	// Hide track, album (strict album_artist match), and artist for alice.
	if _, err := store.AddHiddenItem(ctx, "alice", db.HiddenItem{Kind: "track", SHA256: "AAA111"}); err != nil {
		t.Fatalf("hide track: %v", err)
	}
	if _, err := store.AddHiddenItem(ctx, "alice", db.HiddenItem{
		Kind:        "album",
		Album:       "  shared album  ",
		AlbumArtist: "main aa",
	}); err != nil {
		t.Fatalf("hide album: %v", err)
	}
	if _, err := store.AddHiddenItem(ctx, "alice", db.HiddenItem{Kind: "artist", Artist: " hidden artist "}); err != nil {
		t.Fatalf("hide artist: %v", err)
	}

	// Insert a future track matching the hidden artist rule.
	insert("eee555", "Future Song", "Hidden Artist", "New Album", "")

	// Alice should only see ccc333 (different album_artist on "Shared Album").
	aliceTracks, err := store.ListTracks(ctx, db.TrackFilter{HiddenForUser: "alice"})
	if err != nil {
		t.Fatalf("list alice tracks: %v", err)
	}
	if len(aliceTracks) != 1 || aliceTracks[0].SHA256 != "ccc333" {
		t.Fatalf("expected only ccc333 for alice, got %+v", aliceTracks)
	}

	// Bob should see all 5 tracks.
	bobTracks, err := store.ListTracks(ctx, db.TrackFilter{HiddenForUser: "bob"})
	if err != nil {
		t.Fatalf("list bob tracks: %v", err)
	}
	if len(bobTracks) != 5 {
		t.Fatalf("expected 5 tracks for bob, got %d", len(bobTracks))
	}

	// Artists & Albums filtered for alice.
	aliceArtists, err := store.ListArtistsForUser(ctx, "alice")
	if err != nil {
		t.Fatalf("list alice artists: %v", err)
	}
	if len(aliceArtists) != 1 || aliceArtists[0].Artist != "Artist Three" {
		t.Fatalf("expected only Artist Three for alice, got %+v", aliceArtists)
	}
	aliceAlbums, err := store.ListAlbumsForUser(ctx, "", "alice")
	if err != nil {
		t.Fatalf("list alice albums: %v", err)
	}
	if len(aliceAlbums) != 1 || aliceAlbums[0].Album != "Shared Album" || len(aliceAlbums[0].Tracks) != 1 {
		t.Fatalf("expected only Shared Album (1 track) for alice, got %+v", aliceAlbums)
	}

	// Search excludes hidden by default, includes with includeHidden=true.
	srHidden, err := store.SearchWithOptions(ctx, "alice", "Song", "", "", "", false)
	if err != nil {
		t.Fatalf("search hidden: %v", err)
	}
	if len(srHidden.Tracks) != 1 || srHidden.Tracks[0].SHA256 != "ccc333" {
		t.Fatalf("expected only ccc333 in alice search, got %+v", srHidden.Tracks)
	}
	srAll, err := store.SearchWithOptions(ctx, "alice", "Song", "", "", "", true)
	if err != nil {
		t.Fatalf("search all: %v", err)
	}
	if len(srAll.Tracks) != 5 {
		t.Fatalf("expected 5 tracks in includeHidden search, got %d", len(srAll.Tracks))
	}

	// Stars unaffected by hidden rules.
	starred, err := store.ListStarredTracks(ctx, "alice")
	if err != nil {
		t.Fatalf("list stars: %v", err)
	}
	if len(starred) != 1 || starred[0].SHA256 != "aaa111" {
		t.Fatalf("expected starred track aaa111 unaffected, got %+v", starred)
	}

	// Unhide artist and confirm both existing and future tracks reappear.
	removed, err := store.DeleteHiddenItem(ctx, "alice", db.HiddenItem{Kind: "artist", Artist: "hidden artist"})
	if err != nil || !removed {
		t.Fatalf("delete hidden artist: removed=%v err=%v", removed, err)
	}
	aliceTracks, err = store.ListTracks(ctx, db.TrackFilter{HiddenForUser: "alice"})
	if err != nil {
		t.Fatalf("list alice tracks after unhide: %v", err)
	}
	if len(aliceTracks) != 3 {
		t.Fatalf("expected 3 tracks after unhiding artist, got %d", len(aliceTracks))
	}
}
