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
