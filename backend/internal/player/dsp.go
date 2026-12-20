package player

import (
	"math"
	"sync/atomic"

	"github.com/gopxl/beep/v2"
)

const (
	// Adaptive loudness normalization parameters.
	normTargetRMS   = 0.1585 // ~ -16 dBFS target RMS (balanced for music)
	normGateRMS     = 0.005  // ~ -46 dBFS noise gate so silence/fade-outs aren't boosted
	normMinGain     = 0.2512 // -12 dB max attenuation
	normMaxGain     = 2.8184 // +9 dB max boost
	normRMSWindowS  = 1.5    // RMS integration window (seconds)
	normAttackS     = 0.25   // faster gain reduction on loud passages (seconds)
	normReleaseS    = 0.80   // gentler gain increase on quiet passages (seconds)

	// Soft-knee peak limiter parameters.
	limiterCeiling   = 0.8913 // -1.0 dBFS ceiling
	limiterThreshold = 0.75   // ~ -2.5 dBFS soft-knee start
	limiterReleaseS  = 0.12   // peak envelope release (seconds)
)

// biquad represents a stereo RBJ Audio EQ Cookbook biquad filter
// using Direct Form II Transposed for low noise and numerical stability.
type biquad struct {
	b0, b1, b2 float64
	a1, a2     float64
	z1L, z2L   float64
	z1R, z2R   float64
}

func (f *biquad) reset() {
	f.z1L, f.z2L = 0, 0
	f.z1R, f.z2R = 0, 0
}

func (f *biquad) process(l, r float64) (float64, float64) {
	outL := f.b0*l + f.z1L
	f.z1L = f.b1*l - f.a1*outL + f.z2L
	f.z2L = f.b2*l - f.a2*outL

	outR := f.b0*r + f.z1R
	f.z1R = f.b1*r - f.a1*outR + f.z2R
	f.z2R = f.b2*r - f.a2*outR

	return outL, outR
}

func newHighPassBiquad(sampleRate, freq, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	a0 := 1 + alpha
	return biquad{
		b0: ((1 + cosW) / 2) / a0,
		b1: (-(1 + cosW)) / a0,
		b2: ((1 + cosW) / 2) / a0,
		a1: (-2 * cosW) / a0,
		a2: (1 - alpha) / a0,
	}
}

func newLowShelfBiquad(sampleRate, freq, gainDB, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	A := math.Pow(10, gainDB/40)
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	twoSqrtAAlpha := 2 * math.Sqrt(A) * alpha
	a0 := (A + 1) + (A-1)*cosW + twoSqrtAAlpha
	return biquad{
		b0: (A * ((A + 1) - (A-1)*cosW + twoSqrtAAlpha)) / a0,
		b1: (2 * A * ((A - 1) - (A+1)*cosW)) / a0,
		b2: (A * ((A + 1) - (A-1)*cosW - twoSqrtAAlpha)) / a0,
		a1: (-2 * ((A - 1) + (A+1)*cosW)) / a0,
		a2: ((A + 1) + (A-1)*cosW - twoSqrtAAlpha) / a0,
	}
}

func newHighShelfBiquad(sampleRate, freq, gainDB, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	A := math.Pow(10, gainDB/40)
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	twoSqrtAAlpha := 2 * math.Sqrt(A) * alpha
	a0 := (A + 1) - (A-1)*cosW + twoSqrtAAlpha
	return biquad{
		b0: (A * ((A + 1) + (A-1)*cosW + twoSqrtAAlpha)) / a0,
		b1: (-2 * A * ((A - 1) + (A+1)*cosW)) / a0,
		b2: (A * ((A + 1) + (A-1)*cosW - twoSqrtAAlpha)) / a0,
		a1: (2 * ((A - 1) - (A+1)*cosW)) / a0,
		a2: ((A + 1) - (A-1)*cosW - twoSqrtAAlpha) / a0,
	}
}

func newPeakingBiquad(sampleRate, freq, gainDB, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	A := math.Pow(10, gainDB/40)
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	a0 := 1 + alpha/A
	return biquad{
		b0: (1 + alpha*A) / a0,
		b1: (-2 * cosW) / a0,
		b2: (1 - alpha*A) / a0,
		a1: (-2 * cosW) / a0,
		a2: (1 - alpha/A) / a0,
	}
}

// MasteringParams holds optional per-track static optimization parameters from whole-track analysis.
// When HasStatic is false, MasteringStreamer falls back to real-time adaptive normalization.
type MasteringParams struct {
	HasStatic bool
	GainDB    float64
	EQLowDB   float64
	EQHighDB  float64
}

// MasteringStreamer applies real-time, pure-Go playback optimization:
//  1. Subtle mastering EQ (sub-rumble HPF, warm low shelf, gentle presence dip, air high shelf)
//  2. Loudness normalization:
//     - Static per-track gain when whole-track analysis params are provided (zero pumping)
//     - Real-time noise-gated RMS follower targeting ~-16 dBFS otherwise
//  3. Soft-knee peak limiter (ceiling at -1.0 dBFS to prevent clipping)
//
// When enabled is false, samples pass through completely unmodified (bit-perfect bypass).
type MasteringStreamer struct {
	src        beep.Streamer
	enabled    *atomic.Bool
	params     *atomic.Pointer[MasteringParams]
	wasEnabled bool

	sampleRate float64
	filters    [4]biquad
	lastLowDB  float64
	lastHighDB float64

	rmsCoeff     float64
	attackCoeff  float64
	releaseCoeff float64
	limiterCoeff float64
	rmsSq        float64
	currentGain  float64
	limiterEnv   float64
}

// NewMasteringStreamer wraps src with a MasteringStreamer controlled by enabled and optional params.
func NewMasteringStreamer(src beep.Streamer, sampleRate beep.SampleRate, enabled *atomic.Bool, params *atomic.Pointer[MasteringParams]) *MasteringStreamer {
	m := &MasteringStreamer{
		src:         src,
		enabled:     enabled,
		params:      params,
		currentGain: 1.0,
		rmsSq:       normTargetRMS * normTargetRMS,
		lastLowDB:   1.5,
		lastHighDB:  1.8,
	}
	m.SetSampleRate(sampleRate)
	return m
}

// SetSampleRate recomputes filter and envelope coefficients for sampleRate.
func (m *MasteringStreamer) SetSampleRate(sr beep.SampleRate) {
	rate := float64(sr)
	if rate <= 0 {
		rate = 44100
	}
	if rate == m.sampleRate {
		return
	}
	m.sampleRate = rate
	// Subtle CD remastering EQ curve:
	// - 28 Hz HPF (remove sub-rumble / DC offset)
	// - 110 Hz +1.5 dB low shelf (subtle warmth/body)
	// - 3.2 kHz -0.8 dB gentle dip (reduce digital harshness)
	// - 10.5 kHz +1.8 dB high shelf (gentle air/clarity)
	m.filters[0] = newHighPassBiquad(rate, 28, 0.707)
	m.filters[1] = newLowShelfBiquad(rate, 110, 1.5, 0.707)
	m.filters[2] = newPeakingBiquad(rate, 3200, -0.8, 1.4)
	m.filters[3] = newHighShelfBiquad(rate, 10500, 1.8, 0.707)

	m.rmsCoeff = 1 - math.Exp(-1/(rate*normRMSWindowS))
	m.attackCoeff = 1 - math.Exp(-1/(rate*normAttackS))
	m.releaseCoeff = 1 - math.Exp(-1/(rate*normReleaseS))
	m.limiterCoeff = 1 - math.Exp(-1/(rate*limiterReleaseS))
}

// Reset clears internal filter and envelope state.
func (m *MasteringStreamer) Reset() {
	for i := range m.filters {
		m.filters[i].reset()
	}
	m.rmsSq = normTargetRMS * normTargetRMS
	m.currentGain = 1.0
	m.limiterEnv = 0
}

func (m *MasteringStreamer) Stream(samples [][2]float64) (int, bool) {
	n, ok := m.src.Stream(samples)
	if n == 0 {
		return n, ok
	}

	on := m.enabled != nil && m.enabled.Load()
	if !on {
		m.wasEnabled = false
		return n, ok
	}
	if !m.wasEnabled {
		m.Reset()
		m.wasEnabled = true
	}

	var p MasteringParams
	if m.params != nil {
		if loaded := m.params.Load(); loaded != nil {
			p = *loaded
		}
	}

	// Update shelf EQ coefficients if per-track static curve changed.
	lowDB := 1.5
	highDB := 1.8
	if p.HasStatic {
		lowDB = p.EQLowDB
		highDB = p.EQHighDB
	}
	if lowDB != m.lastLowDB {
		m.filters[1] = newLowShelfBiquad(m.sampleRate, 110, lowDB, 0.707)
		m.lastLowDB = lowDB
	}
	if highDB != m.lastHighDB {
		m.filters[3] = newHighShelfBiquad(m.sampleRate, 10500, highDB, 0.707)
		m.lastHighDB = highDB
	}

	staticGain := 1.0
	if p.HasStatic {
		staticGain = dbToLinear(clamp(p.GainDB, minGainDB, maxGainDB))
	}

	for i := 0; i < n; i++ {
		l, r := samples[i][0], samples[i][1]

		// 1. Subtle mastering EQ.
		for f := range m.filters {
			l, r = m.filters[f].process(l, r)
		}

		// 2. Loudness normalization (static per-track gain when analyzed, adaptive RMS otherwise).
		if p.HasStatic {
			l *= staticGain
			r *= staticGain
		} else {
			power := 0.5 * (l*l + r*r)
			if power > normGateRMS*normGateRMS {
				m.rmsSq += m.rmsCoeff * (power - m.rmsSq)
			}
			rms := math.Sqrt(m.rmsSq)
			targetGain := m.currentGain
			if rms >= normGateRMS {
				targetGain = normTargetRMS / rms
				if targetGain < normMinGain {
					targetGain = normMinGain
				} else if targetGain > normMaxGain {
					targetGain = normMaxGain
				}
			}
			if targetGain < m.currentGain {
				m.currentGain += m.attackCoeff * (targetGain - m.currentGain)
			} else {
				m.currentGain += m.releaseCoeff * (targetGain - m.currentGain)
			}
			l *= m.currentGain
			r *= m.currentGain
		}

		// 3. Stereo-linked soft-knee peak limiter (ceiling at -1.0 dBFS).
		peak := math.Abs(l)
		if ar := math.Abs(r); ar > peak {
			peak = ar
		}
		if peak > m.limiterEnv {
			m.limiterEnv = peak
		} else {
			m.limiterEnv += m.limiterCoeff * (peak - m.limiterEnv)
		}
		if m.limiterEnv > limiterThreshold {
			excess := m.limiterEnv - limiterThreshold
			headroom := limiterCeiling - limiterThreshold
			compressed := limiterThreshold + headroom*math.Tanh(excess/headroom)
			scale := compressed / m.limiterEnv
			l *= scale
			r *= scale
		}

		// Final safety clamp.
		if l > limiterCeiling {
			l = limiterCeiling
		} else if l < -limiterCeiling {
			l = -limiterCeiling
		}
		if r > limiterCeiling {
			r = limiterCeiling
		} else if r < -limiterCeiling {
			r = -limiterCeiling
		}

		samples[i][0] = l
		samples[i][1] = r
	}

	return n, ok
}

func (m *MasteringStreamer) Err() error {
	return m.src.Err()
}
