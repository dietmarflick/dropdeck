package player

import (
	"math"
	"sync/atomic"
	"testing"

	"github.com/dropdeck/backend/internal/db"
	"github.com/gopxl/beep/v2"
)

type sliceStreamer struct {
	samples [][2]float64
	pos     int
}

func (s *sliceStreamer) Stream(out [][2]float64) (int, bool) {
	if s.pos >= len(s.samples) {
		return 0, false
	}
	n := copy(out, s.samples[s.pos:])
	s.pos += n
	return n, true
}

func (s *sliceStreamer) Err() error { return nil }

func makeSine(sr int, freq, amp float64, seconds float64) [][2]float64 {
	n := int(float64(sr) * seconds)
	buf := make([][2]float64, n)
	for i := 0; i < n; i++ {
		v := amp * math.Sin(2*math.Pi*freq*float64(i)/float64(sr))
		buf[i] = [2]float64{v, v}
	}
	return buf
}

func rmsLevel(samples [][2]float64) float64 {
	if len(samples) == 0 {
		return 0
	}
	var sum float64
	for _, s := range samples {
		sum += 0.5 * (s[0]*s[0] + s[1]*s[1])
	}
	return math.Sqrt(sum / float64(len(samples)))
}

func TestMasteringStreamerBypassIsBitPerfect(t *testing.T) {
	in := makeSine(44100, 1000, 0.25, 0.2)
	src := &sliceStreamer{samples: append([][2]float64(nil), in...)}
	var enabled atomic.Bool
	m := NewMasteringStreamer(src, beep.SampleRate(44100), &enabled, nil)

	out := make([][2]float64, len(in))
	n, ok := m.Stream(out)
	if !ok || n != len(in) {
		t.Fatalf("unexpected stream result: n=%d ok=%v", n, ok)
	}
	for i := range in {
		if out[i] != in[i] {
			t.Fatalf("sample %d modified while bypassed: got %v, want %v", i, out[i], in[i])
		}
	}
}

func TestMasteringStreamerNormalizesQuietSignal(t *testing.T) {
	const sr = 44100
	in := makeSine(sr, 1000, 0.05, 3.0) // quiet (-26 dBFS peak, ~-29 dBFS RMS)
	src := &sliceStreamer{samples: in}
	var enabled atomic.Bool
	enabled.Store(true)
	m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, nil)

	out := make([][2]float64, len(in))
	n, ok := m.Stream(out)
	if !ok || n != len(in) {
		t.Fatalf("unexpected stream result: n=%d ok=%v", n, ok)
	}
	inRMS := rmsLevel(in[len(in)/2:])
	outRMS := rmsLevel(out[len(out)/2:])
	if outRMS <= inRMS*1.5 {
		t.Fatalf("expected normalization to boost quiet signal: inRMS=%.4f outRMS=%.4f", inRMS, outRMS)
	}
}

func TestMasteringStreamerLimiterCapsHotPeaks(t *testing.T) {
	const sr = 44100
	in := makeSine(sr, 1000, 1.8, 1.0) // heavily over-driven
	src := &sliceStreamer{samples: in}
	var enabled atomic.Bool
	enabled.Store(true)
	m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, nil)

	out := make([][2]float64, len(in))
	n, ok := m.Stream(out)
	if !ok || n != len(in) {
		t.Fatalf("unexpected stream result: n=%d ok=%v", n, ok)
	}
	for i := 0; i < n; i++ {
		if math.IsNaN(out[i][0]) || math.IsInf(out[i][0], 0) ||
			math.IsNaN(out[i][1]) || math.IsInf(out[i][1], 0) {
			t.Fatalf("non-finite sample at %d: %v", i, out[i])
		}
		if math.Abs(out[i][0]) > limiterCeiling+1e-9 || math.Abs(out[i][1]) > limiterCeiling+1e-9 {
			t.Fatalf("sample %d exceeded ceiling %.4f: %v", i, limiterCeiling, out[i])
		}
	}
}

func TestMasteringStreamerGateIgnoresNearSilence(t *testing.T) {
	const sr = 44100
	in := makeSine(sr, 1000, 0.0005, 1.0) // well below noise gate
	src := &sliceStreamer{samples: in}
	var enabled atomic.Bool
	enabled.Store(true)
	m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, nil)

	out := make([][2]float64, len(in))
	n, _ := m.Stream(out)
	inRMS := rmsLevel(in[:n])
	outRMS := rmsLevel(out[:n])
	// With noise gate closed, gain stays near 1.0 (not boosted toward target).
	if outRMS > inRMS*1.5 {
		t.Fatalf("noise gate should not boost near-silence: inRMS=%.6f outRMS=%.6f", inRMS, outRMS)
	}
}

func TestMasteringStreamerEQAttenuatesSubRumble(t *testing.T) {
	const sr = 44100
	in := makeSine(sr, 10, 0.2, 2.0) // 10 Hz sub-rumble
	src := &sliceStreamer{samples: in}
	var enabled atomic.Bool
	enabled.Store(true)
	m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, nil)

	// Measure pure EQ stage directly to verify the HPF cuts sub-rumble.
	out := make([][2]float64, len(in))
	copy(out, in)
	for i := range out {
		l, r := out[i][0], out[i][1]
		for f := range m.filters {
			l, r = m.filters[f].process(l, r)
		}
		out[i] = [2]float64{l, r}
	}
	_ = src
	inRMS := rmsLevel(in[len(in)/2:])
	outRMS := rmsLevel(out[len(out)/2:])
	if outRMS >= inRMS*0.5 {
		t.Fatalf("expected sub-rumble HPF to attenuate 10 Hz: inRMS=%.4f outRMS=%.4f", inRMS, outRMS)
	}
}

func TestMasteringStreamerEQPresets(t *testing.T) {
	const sr = 44100
	// Bass signal (60 Hz) should be noticeably louder with EQPresetBass than EQPresetFlat.
	inBass := makeSine(sr, 60, 0.15, 0.5)

	runPreset := func(preset EQPreset) float64 {
		src := &sliceStreamer{samples: append([][2]float64(nil), inBass...)}
		var enabled atomic.Bool
		enabled.Store(true)
		var params atomic.Pointer[MasteringParams]
		params.Store(&MasteringParams{HasStatic: true, GainDB: 0, Preset: preset})
		m := NewMasteringStreamer(src, beep.SampleRate(sr), &enabled, &params)
		out := make([][2]float64, len(inBass))
		n, _ := m.Stream(out)
		return rmsLevel(out[n/2 : n])
	}

	flatRMS := runPreset(EQPresetFlat)
	bassRMS := runPreset(EQPresetBass)
	if bassRMS <= flatRMS*1.25 {
		t.Fatalf("expected bass preset to boost 60 Hz over flat: flat=%.4f bass=%.4f", flatRMS, bassRMS)
	}
}

func TestManagerSetEQPreset(t *testing.T) {
	backend := NewNoopBackend()
	pm := NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	if err := pm.SetEQPreset(EQPresetRock); err != nil {
		t.Fatalf("SetEQPreset: %v", err)
	}
	if pm.State().EQPreset != EQPresetRock {
		t.Fatalf("expected eq_preset=rock, got %s", pm.State().EQPreset)
	}
	if backend.LastMasteringParams().Preset != EQPresetRock {
		t.Fatalf("expected backend preset=rock, got %s", backend.LastMasteringParams().Preset)
	}
}

func TestManagerSetEQBandsCustomClamps(t *testing.T) {
	backend := NewNoopBackend()
	pm := NewManager(backend, func(tr db.Track) string { return "/tmp/" + tr.SHA256 + tr.Ext })
	defer pm.Close()

	if err := pm.SetEQBands(EQBands{LowDB: 9.0, MudDB: -1.5, PresenceDB: 2.0, HighDB: -8.0}); err != nil {
		t.Fatalf("SetEQBands: %v", err)
	}
	st := pm.State()
	if st.EQPreset != EQPresetCustom {
		t.Fatalf("expected eq_preset=custom, got %s", st.EQPreset)
	}
	if st.EQBands.LowDB != 6.0 || st.EQBands.HighDB != -6.0 || st.EQBands.MudDB != -1.5 || st.EQBands.PresenceDB != 2.0 {
		t.Fatalf("unexpected clamped bands: %+v", st.EQBands)
	}
	got := backend.LastMasteringParams()
	if got.Preset != EQPresetCustom || got.CustomBands.LowDB != 6.0 {
		t.Fatalf("expected backend custom bands propagated, got %+v", got)
	}
}
