package player

import (
	"context"
	"math"
	"path/filepath"
	"sync/atomic"
	"testing"

	"github.com/dropdeck/backend/internal/db"
	"github.com/gopxl/beep/v2"
)

func TestAnalyzeStreamerQuietAndLoud(t *testing.T) {
	const sr = 44100

	// Quiet signal (~-29 dBFS RMS) should get a positive gain boost.
	quiet := makeSine(sr, 440, 0.05, 1.0)
	qa, err := AnalyzeStreamer(&sliceStreamer{samples: quiet}, beep.SampleRate(sr))
	if err != nil {
		t.Fatalf("AnalyzeStreamer quiet: %v", err)
	}
	if qa.GainDB <= 0 {
		t.Fatalf("expected positive gain for quiet track, got %+v", qa)
	}
	if qa.Version != AnalysisVersion {
		t.Fatalf("expected version %d, got %d", AnalysisVersion, qa.Version)
	}
	if qa.EQLowDB < minEQTrimDB || qa.EQLowDB > maxEQTrimDB {
		t.Fatalf("eq_low_db out of range: %.2f", qa.EQLowDB)
	}
	if qa.EQHighDB < minEQTrimDB || qa.EQHighDB > maxEQTrimDB {
		t.Fatalf("eq_high_db out of range: %.2f", qa.EQHighDB)
	}

	// Loud signal (0 dBFS peak) should get negative gain so peak+gain <= peakCeilingDB.
	loud := makeSine(sr, 1000, 0.99, 1.0)
	la, err := AnalyzeStreamer(&sliceStreamer{samples: loud}, beep.SampleRate(sr))
	if err != nil {
		t.Fatalf("AnalyzeStreamer loud: %v", err)
	}
	if la.GainDB >= 0 {
		t.Fatalf("expected negative gain for loud track, got %+v", la)
	}
	if la.PeakDB+la.GainDB > peakCeilingDB+0.05 {
		t.Fatalf("expected peak+gain <= %.1f dBFS, got peak=%.2f gain=%.2f", peakCeilingDB, la.PeakDB, la.GainDB)
	}
}

func TestMasteringStreamerStaticModePreservesExactGain(t *testing.T) {
	const sr = 44100
	in := makeSine(sr, 440, 0.1, 0.5)
	src := &sliceStreamer{samples: in}

	var enabled atomic.Bool
	enabled.Store(true)
	var params atomic.Pointer[MasteringParams]
	params.Store(&MasteringParams{
		HasStatic: true,
		GainDB:    6.0, // ~2x linear
		EQLowDB:   0.0,
		EQHighDB:  0.0,
	})
	m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, &params)

	out := make([][2]float64, len(in))
	n, ok := m.Stream(out)
	if !ok || n != len(in) {
		t.Fatalf("unexpected stream result: n=%d ok=%v", n, ok)
	}
	inRMS := rmsLevel(in[len(in)/2:])
	outRMS := rmsLevel(out[len(out)/2:])
	ratio := outRMS / inRMS
	if math.Abs(ratio-dbToLinear(6.0)) > 0.15 {
		t.Fatalf("expected ~%.2fx static gain ratio, got %.2fx", dbToLinear(6.0), ratio)
	}
}

func TestStoreTrackAnalysisRoundTripAndUnanalyzed(t *testing.T) {
	store, err := db.Open(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	if _, err := store.InsertTrack(ctx, db.Track{
		SHA256:           "sha1",
		Ext:              ".flac",
		OriginalFilename: "a.flac",
		Title:            "Track A",
		Artist:           "Artist",
		Album:            "Album",
		UploadedBy:       "alice",
	}); err != nil {
		t.Fatalf("InsertOrClaimTrack: %v", err)
	}

	unanalyzed, err := store.ListUnanalyzedTracks(ctx, AnalysisVersion)
	if err != nil || len(unanalyzed) != 1 || unanalyzed[0].SHA256 != "sha1" {
		t.Fatalf("expected sha1 unanalyzed, got %+v (err=%v)", unanalyzed, err)
	}

	want := db.TrackAnalysis{
		TrackSHA256: "sha1",
		RMSDB:       -18.5,
		PeakDB:      -1.2,
		GainDB:      2.5,
		EQLowDB:     0.8,
		EQHighDB:    1.1,
		Version:     AnalysisVersion,
	}
	if err := store.UpsertTrackAnalysis(ctx, want); err != nil {
		t.Fatalf("UpsertTrackAnalysis: %v", err)
	}

	got, err := store.GetTrackAnalysis(ctx, "sha1")
	if err != nil {
		t.Fatalf("GetTrackAnalysis: %v", err)
	}
	if got.GainDB != want.GainDB || got.RMSDB != want.RMSDB || got.EQLowDB != want.EQLowDB {
		t.Fatalf("mismatch: got %+v want %+v", got, want)
	}

	unanalyzed, err = store.ListUnanalyzedTracks(ctx, AnalysisVersion)
	if err != nil || len(unanalyzed) != 0 {
		t.Fatalf("expected 0 unanalyzed after upsert, got %+v (err=%v)", unanalyzed, err)
	}
}

func TestManagerAppliesStaticAnalysisParamsOnPlay(t *testing.T) {
	backend := NewNoopBackend()
	pm := NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	pm.SetAnalysisLookup(func(sha string) (db.TrackAnalysis, bool) {
		if sha == "analyzed" {
			return db.TrackAnalysis{
				TrackSHA256: "analyzed",
				GainDB:      3.2,
				EQLowDB:     1.1,
				EQHighDB:    0.9,
				Version:     AnalysisVersion,
			}, true
		}
		return db.TrackAnalysis{}, false
	})

	if err := pm.PlayTrack(db.Track{SHA256: "analyzed", Ext: ".flac", Title: "A"}); err != nil {
		t.Fatalf("PlayTrack analyzed: %v", err)
	}
	got := backend.LastMasteringParams()
	if !got.HasStatic || got.GainDB != 3.2 || got.EQLowDB != 1.1 || got.EQHighDB != 0.9 {
		t.Fatalf("unexpected static params: %+v", got)
	}

	if err := pm.PlayTrack(db.Track{SHA256: "unanalyzed", Ext: ".flac", Title: "B"}); err != nil {
		t.Fatalf("PlayTrack unanalyzed: %v", err)
	}
	if backend.LastMasteringParams().HasStatic {
		t.Fatalf("expected fallback to adaptive mode for unanalyzed track, got %+v", backend.LastMasteringParams())
	}
}
