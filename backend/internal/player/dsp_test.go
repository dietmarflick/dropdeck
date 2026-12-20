package player

import (
	"math"
	"sync/atomic"
	"testing"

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
	in := makeSine(sr, 440, 0.05, 3.0) // quiet (-26 dBFS peak, ~-29 dBFS RMS)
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
