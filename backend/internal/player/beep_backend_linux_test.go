//go:build linux

package player

import (
	"math"
	"testing"
)

func TestPCMCandidatesOrder(t *testing.T) {
	cands := pcmCandidates(96000, 44100)
	if len(cands) != 8 {
		t.Fatalf("expected 8 candidates, got %d", len(cands))
	}
	want := []pcmCandidate{
		{format: sndPCMFormatS32LE, rate: 96000, softResample: 0},
		{format: sndPCMFormatS32LE, rate: 96000, softResample: 1},
		{format: sndPCMFormatS16LE, rate: 96000, softResample: 0},
		{format: sndPCMFormatS16LE, rate: 96000, softResample: 1},
		{format: sndPCMFormatS32LE, rate: 44100, softResample: 0},
		{format: sndPCMFormatS32LE, rate: 44100, softResample: 1},
		{format: sndPCMFormatS16LE, rate: 44100, softResample: 0},
		{format: sndPCMFormatS16LE, rate: 44100, softResample: 1},
	}
	for i := range want {
		if cands[i] != want[i] {
			t.Fatalf("candidate[%d] = %+v, want %+v", i, cands[i], want[i])
		}
	}

	same := pcmCandidates(44100, 44100)
	if len(same) != 4 {
		t.Fatalf("expected 4 candidates when target == default, got %d", len(same))
	}
}

func TestConfigurePCMParamsFallback(t *testing.T) {
	var attempts []pcmCandidate
	lib := &alsaLib{
		sndPCMSetPars: func(_ uintptr, format int32, _ int32, _ uint32, rate uint32, softResample int32, _ uint32) int32 {
			attempts = append(attempts, pcmCandidate{format: format, rate: rate, softResample: softResample})
			if format == sndPCMFormatS16LE && rate == 44100 && softResample == 1 {
				return 0
			}
			return -22 // EINVAL
		},
	}

	got, err := configurePCMParams(lib, 1, 96000, 44100)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	want := pcmCandidate{format: sndPCMFormatS16LE, rate: 44100, softResample: 1}
	if got != want {
		t.Fatalf("chosen = %+v, want %+v", got, want)
	}
	if len(attempts) != 8 {
		t.Fatalf("expected 8 attempts before fallback succeeded, got %d", len(attempts))
	}
}

func TestFloatToInt32(t *testing.T) {
	cases := []struct {
		in   float64
		want int32
	}{
		{0, 0},
		{1, math.MaxInt32},
		{1.5, math.MaxInt32},
		{-1, -math.MaxInt32},
		{-1.5, -math.MaxInt32},
		{0.5, 1073741823},
		{-0.5, -1073741823},
	}
	for _, tc := range cases {
		if got := floatToInt32(tc.in); got != tc.want {
			t.Errorf("floatToInt32(%v) = %d, want %d", tc.in, got, tc.want)
		}
	}
}

func TestFloatToInt16(t *testing.T) {
	if got := floatToInt16(1.2); got != 32767 {
		t.Fatalf("expected clamped 32767, got %d", got)
	}
	if got := floatToInt16(-1.2); got != -32767 {
		t.Fatalf("expected clamped -32767, got %d", got)
	}
}

func TestStopReleasesAndReconfigureReopensPCM(t *testing.T) {
	var nextHandle uintptr = 1
	var opened, dropped, closed int

	lib := &alsaLib{
		sndPCMOpen: func(pcm *uintptr, _ string, _ int32, _ int32) int32 {
			opened++
			*pcm = nextHandle
			nextHandle++
			return 0
		},
		sndPCMSetPars: func(_ uintptr, _ int32, _ int32, _ uint32, _ uint32, _ int32, _ uint32) int32 {
			return 0
		},
		sndPCMDrop: func(_ uintptr) int32 {
			dropped++
			return 0
		},
		sndPCMClose: func(_ uintptr) int32 {
			closed++
			return 0
		},
	}

	b := &BeepBackend{
		alsa:        lib,
		device:      "hw:0,0",
		defaultRate: 44100,
	}

	if err := b.reconfigurePCM(48000); err != nil {
		t.Fatalf("reconfigurePCM(48000): %v", err)
	}
	if b.pcm == 0 || opened != 1 || closed != 0 {
		t.Fatalf("expected open handle (pcm=%d opened=%d closed=%d)", b.pcm, opened, closed)
	}

	if err := b.Stop(); err != nil {
		t.Fatalf("Stop: %v", err)
	}
	if b.pcm != 0 || dropped != 1 || closed != 1 {
		t.Fatalf("expected released handle after Stop (pcm=%d dropped=%d closed=%d)", b.pcm, dropped, closed)
	}

	// Second Stop while idle should be a safe no-op.
	if err := b.Stop(); err != nil {
		t.Fatalf("second Stop: %v", err)
	}
	if dropped != 1 || closed != 1 {
		t.Fatalf("expected no-op on idle Stop (dropped=%d closed=%d)", dropped, closed)
	}

	if err := b.reconfigurePCM(96000); err != nil {
		t.Fatalf("reconfigurePCM(96000): %v", err)
	}
	if b.pcm == 0 || opened != 2 || b.sampleRate != 96000 {
		t.Fatalf("expected reopened handle at 96000Hz (pcm=%d opened=%d rate=%d)", b.pcm, opened, b.sampleRate)
	}
}
