package player_test

import (
	"testing"

	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/player"
)

func TestManagerQueueAndControls(t *testing.T) {
	backend := player.NewNoopBackend()
	pm := player.NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	t1 := db.Track{SHA256: "aaa", Ext: ".mp3", Title: "One", DurationMs: 120000}
	t2 := db.Track{SHA256: "bbb", Ext: ".mp3", Title: "Two", DurationMs: 180000}
	t3 := db.Track{SHA256: "ccc", Ext: ".mp3", Title: "Three", DurationMs: 90000}

	if err := pm.PlayTrack(t1); err != nil {
		t.Fatalf("PlayTrack: %v", err)
	}
	st := pm.State()
	if st.Status != player.StatusPlaying || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != "aaa" {
		t.Fatalf("unexpected state after play: %+v", st)
	}

	if err := pm.QueueAdd(t3); err != nil {
		t.Fatalf("QueueAdd: %v", err)
	}
	if err := pm.QueuePlayNext(t2); err != nil {
		t.Fatalf("QueuePlayNext: %v", err)
	}

	st = pm.State()
	if len(st.Queue) != 3 || st.Queue[1].SHA256 != "bbb" || st.Queue[2].SHA256 != "ccc" {
		t.Fatalf("unexpected queue order: %+v", st.Queue)
	}

	if err := pm.Next(); err != nil {
		t.Fatalf("Next: %v", err)
	}
	if pm.State().CurrentTrack.SHA256 != "bbb" {
		t.Fatalf("expected bbb, got %s", pm.State().CurrentTrack.SHA256)
	}

	if err := pm.Pause(); err != nil {
		t.Fatalf("Pause: %v", err)
	}
	if pm.State().Status != player.StatusPaused {
		t.Fatalf("expected paused")
	}

	if err := pm.SetVolume(0.4); err != nil {
		t.Fatalf("SetVolume: %v", err)
	}
	if pm.State().Volume != 0.4 {
		t.Fatalf("expected volume 0.4, got %v", pm.State().Volume)
	}

	repeatAll := player.RepeatAll
	shuf := true
	gapless := true
	optimize := true
	if err := pm.SetMode(&shuf, &repeatAll, &gapless, &optimize); err != nil {
		t.Fatalf("SetMode: %v", err)
	}
	st = pm.State()
	if !st.Shuffle || st.Repeat != player.RepeatAll || !st.Gapless || !st.Optimize {
		t.Fatalf("unexpected mode: %+v", st)
	}
	if !backend.OptimizeEnabled() {
		t.Fatalf("expected backend optimize=true")
	}
}

func TestManagerGaplessPreloadAndAdvance(t *testing.T) {
	backend := player.NewNoopBackend()
	pm := player.NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	t1 := db.Track{SHA256: "aaa", Ext: ".mp3", Title: "One", DurationMs: 120000}
	t2 := db.Track{SHA256: "bbb", Ext: ".mp3", Title: "Two", DurationMs: 180000}
	t3 := db.Track{SHA256: "ccc", Ext: ".mp3", Title: "Three", DurationMs: 90000}

	if err := pm.ReplaceQueueAndPlay([]db.Track{t1, t2, t3}); err != nil {
		t.Fatalf("ReplaceQueueAndPlay: %v", err)
	}
	if backend.PreparedNextPath() != "" {
		t.Fatalf("expected no prepared next track when gapless is disabled, got %q", backend.PreparedNextPath())
	}

	gapless := true
	if err := pm.SetMode(nil, nil, &gapless, nil); err != nil {
		t.Fatalf("SetMode gapless: %v", err)
	}
	if backend.PreparedNextPath() != "/tmp/bbb.mp3" {
		t.Fatalf("expected /tmp/bbb.mp3 prepared, got %q", backend.PreparedNextPath())
	}

	if !backend.TriggerGaplessAdvance() {
		t.Fatalf("expected TriggerGaplessAdvance to succeed")
	}
	st := pm.State()
	if st.QueueIndex != 1 || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != "bbb" {
		t.Fatalf("expected queue index 1 (bbb), got %+v", st)
	}
	if backend.PreparedNextPath() != "/tmp/ccc.mp3" {
		t.Fatalf("expected /tmp/ccc.mp3 prepared after advance, got %q", backend.PreparedNextPath())
	}

	gapless = false
	if err := pm.SetMode(nil, nil, &gapless, nil); err != nil {
		t.Fatalf("SetMode gapless=false: %v", err)
	}
	if backend.PreparedNextPath() != "" {
		t.Fatalf("expected prepared next track cleared when gapless disabled, got %q", backend.PreparedNextPath())
	}
}

func TestQueueRemoveWhilePausedDoesNotAutoPlay(t *testing.T) {
	backend := player.NewNoopBackend()
	pm := player.NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	t1 := db.Track{SHA256: "aaa", Ext: ".mp3", Title: "One", DurationMs: 120000}
	t2 := db.Track{SHA256: "bbb", Ext: ".mp3", Title: "Two", DurationMs: 180000}

	if err := pm.ReplaceQueueAndPlay([]db.Track{t1, t2}); err != nil {
		t.Fatalf("ReplaceQueueAndPlay: %v", err)
	}
	if err := pm.Pause(); err != nil {
		t.Fatalf("Pause: %v", err)
	}
	if err := pm.QueueRemove(0); err != nil {
		t.Fatalf("QueueRemove: %v", err)
	}
	st := pm.State()
	if st.Status != player.StatusStopped {
		t.Fatalf("expected stopped after removing current track while paused, got %s", st.Status)
	}
	if len(st.Queue) != 1 || st.Queue[0].SHA256 != "bbb" || st.QueueIndex != 0 {
		t.Fatalf("unexpected queue state after remove: %+v", st)
	}
}

func TestManagerRadioLiveBehavior(t *testing.T) {
	backend := player.NewNoopBackend()
	playCalls := 0
	var lastOnFinished func()
	pm := player.NewManager(
		&radioSpyBackend{
			NoopBackend: backend,
			onPlay: func(onFinished func()) {
				playCalls++
				lastOnFinished = onFinished
			},
		},
		func(tr db.Track) string { return "radio://" + tr.SHA256 },
	)
	defer pm.Close()

	r1 := db.Track{SHA256: "radio:uuid-1", Ext: ".radio", Title: "Radio One", Artist: "Germany"}
	r2 := db.Track{SHA256: "radio:uuid-2", Ext: ".radio", Title: "Radio Two", Artist: "Austria"}

	gapless := true
	if err := pm.SetMode(nil, nil, &gapless, nil); err != nil {
		t.Fatalf("SetMode: %v", err)
	}

	if err := pm.ReplaceQueueAndPlay([]db.Track{r1, r2}); err != nil {
		t.Fatalf("ReplaceQueueAndPlay: %v", err)
	}
	if playCalls != 1 {
		t.Fatalf("expected 1 play call, got %d", playCalls)
	}
	// Gapless must NOT prepare next live radio stream.
	if backend.PreparedNextPath() != "" {
		t.Fatalf("expected empty prepared next path for radio, got %q", backend.PreparedNextPath())
	}

	// SeekTo must be a no-op for radio.
	if err := pm.SeekTo(15000); err != nil {
		t.Fatalf("SeekTo: %v", err)
	}

	// UpdateTrackArtist updates live ICY metadata.
	pm.UpdateTrackArtist("radio:uuid-1", "Miles Davis - Blue in Green")
	if got := pm.State().CurrentTrack.Artist; got != "Miles Davis - Blue in Green" {
		t.Fatalf("expected updated live artist, got %q", got)
	}

	// Pause stops stream; Resume reconnects live (increments playCalls).
	if err := pm.Pause(); err != nil {
		t.Fatalf("Pause: %v", err)
	}
	if pm.State().Status != player.StatusPaused {
		t.Fatalf("expected paused, got %s", pm.State().Status)
	}
	if err := pm.Resume(); err != nil {
		t.Fatalf("Resume: %v", err)
	}
	if playCalls != 2 || pm.State().Status != player.StatusPlaying {
		t.Fatalf("expected live reconnect on resume (playCalls=%d, status=%s)", playCalls, pm.State().Status)
	}

	// Stream drop stops cleanly rather than advancing to next station.
	if lastOnFinished == nil {
		t.Fatalf("expected onFinished callback")
	}
	lastOnFinished()
	if st := pm.State(); st.Status != player.StatusStopped || st.QueueIndex != 0 {
		t.Fatalf("expected stopped at index 0 after radio drop, got status=%s idx=%d", st.Status, st.QueueIndex)
	}
}

type radioSpyBackend struct {
	*player.NoopBackend
	onPlay func(onFinished func())
}

func (s *radioSpyBackend) Play(filePath string, volume float64, onFinished func()) (int64, error) {
	if s.onPlay != nil {
		s.onPlay(onFinished)
	}
	return s.NoopBackend.Play(filePath, volume, onFinished)
}

func TestRemoveTracksBySHA256(t *testing.T) {
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	tracks := []db.Track{
		{SHA256: "aaa", Ext: ".wav", Title: "A", DurationMs: 1000},
		{SHA256: "bbb", Ext: ".wav", Title: "B", DurationMs: 2000},
		{SHA256: "ccc", Ext: ".wav", Title: "C", DurationMs: 3000},
	}
	if err := pm.ReplaceQueueAndPlayAt(tracks, 1); err != nil {
		t.Fatalf("ReplaceQueueAndPlayAt: %v", err)
	}

	// Removing track before current shifts queueIndex from 1 to 0 without stopping.
	pm.RemoveTracksBySHA256([]string{"aaa"})
	st := pm.State()
	if len(st.Queue) != 2 || st.QueueIndex != 0 || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != "bbb" {
		t.Fatalf("unexpected state after removing earlier track: %+v", st)
	}

	// Removing currently playing track advances to next track in queue.
	pm.RemoveTracksBySHA256([]string{"bbb"})
	st = pm.State()
	if len(st.Queue) != 1 || st.QueueIndex != 0 || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != "ccc" {
		t.Fatalf("unexpected state after removing current track: %+v", st)
	}

	// Removing last remaining track stops playback cleanly.
	pm.RemoveTracksBySHA256([]string{"ccc"})
	st = pm.State()
	if len(st.Queue) != 0 || st.QueueIndex != -1 || st.Status != player.StatusStopped {
		t.Fatalf("unexpected state after emptying queue: %+v", st)
	}
}
