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
	if err := pm.SetMode(&shuf, &repeatAll, &gapless); err != nil {
		t.Fatalf("SetMode: %v", err)
	}
	st = pm.State()
	if !st.Shuffle || st.Repeat != player.RepeatAll || !st.Gapless {
		t.Fatalf("unexpected mode: %+v", st)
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
	if err := pm.SetMode(nil, nil, &gapless); err != nil {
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
	if err := pm.SetMode(nil, nil, &gapless); err != nil {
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
