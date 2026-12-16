package player

import (
	"math"
	"testing"
)

func TestVolumeToGainCurve(t *testing.T) {
	cases := []struct {
		vol        float64
		wantGain   float64
		wantSilent bool
	}{
		{0.0, 0, true},
		{0.001, 0, true},
		{0.1, math.Log2(0.1) * 2.0, false},
		{0.25, -4.0, false},
		{0.5, -2.0, false},
		{0.8, math.Log2(0.8) * 2.0, false},
		{1.0, 0, false},
	}

	for _, tc := range cases {
		gain, silent := volumeToGain(tc.vol)
		if silent != tc.wantSilent {
			t.Fatalf("volumeToGain(%v): silent=%v, want %v", tc.vol, silent, tc.wantSilent)
		}
		if math.Abs(gain-tc.wantGain) > 1e-9 {
			t.Fatalf("volumeToGain(%v): gain=%v, want %v", tc.vol, gain, tc.wantGain)
		}
	}

	// Verify 0.8 produces noticeably gentler attenuation than the previous 2.5 exponent.
	gain80, _ := volumeToGain(0.8)
	if gain80 <= math.Log2(0.8)*2.5 {
		t.Fatalf("expected 0.8 gain (%v) to be higher than old curve", gain80)
	}
}
