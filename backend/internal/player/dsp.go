package player

import (
	"math"
	"sync/atomic"

	"github.com/gopxl/beep/v2"
)

const (
	// Adaptive loudness normalization parameters.
	normTargetRMS  = 0.2512 // ~ -12.0 dBFS target RMS (full, punchy modern level)
	normGateRMS    = 0.005  // ~ -46 dBFS noise gate so silence/fade-outs aren't boosted
	normMinGain    = 0.7943 // -2 dB max attenuation so loud CDs don't feel quieter
	normMaxGain    = 2.8184 // +9 dB max boost for quiet 80s/90s CDs
	normRMSWindowS = 1.5    // RMS integration window (seconds)
	normAttackS    = 0.25   // faster gain reduction on loud passages (seconds)
	normReleaseS   = 0.80   // gentler gain increase on quiet passages (seconds)

	// Soft-knee peak limiter parameters.
	limiterCeiling   = 0.9661 // -0.3 dBFS ceiling
	limiterThreshold = 0.82   // soft-knee start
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

// EQPreset identifies a musical equalizer voicing preset for Audio Optimize.
type EQPreset string

const (
	EQPresetAuto   EQPreset = "auto"
	EQPresetRock   EQPreset = "rock"
	EQPresetBass   EQPreset = "bass"
	EQPresetVocal  EQPreset = "vocal"
	EQPresetJazz   EQPreset = "jazz"
	EQPresetFlat   EQPreset = "flat"
	EQPresetCustom EQPreset = "custom"
)

// EQBands holds user-adjustable gains (in dB, clamped to [-6, +6]) for the 4 EQ frequency bands.
type EQBands struct {
	LowDB      float64 `json:"low_db"`      // 95 Hz low shelf
	MudDB      float64 `json:"mud_db"`      // 350 Hz peaking
	PresenceDB float64 `json:"presence_db"` // 3.2 kHz peaking
	HighDB     float64 `json:"high_db"`     // 9.5 kHz high shelf
}

// ClampEQBands clamps each band to [-6.0, +6.0] dB.
func ClampEQBands(b EQBands) EQBands {
	return EQBands{
		LowDB:      clamp(b.LowDB, -6.0, 6.0),
		MudDB:      clamp(b.MudDB, -6.0, 6.0),
		PresenceDB: clamp(b.PresenceDB, -6.0, 6.0),
		HighDB:     clamp(b.HighDB, -6.0, 6.0),
	}
}

// NormalizeEQPreset returns a valid EQPreset (defaulting to EQPresetAuto).
func NormalizeEQPreset(p EQPreset) EQPreset {
	switch p {
	case EQPresetAuto, EQPresetRock, EQPresetBass, EQPresetVocal, EQPresetJazz, EQPresetFlat, EQPresetCustom:
		return p
	default:
		return EQPresetAuto
	}
}

type eqCurve struct {
	lowDB      float64 // 95 Hz low shelf
	mudDB      float64 // 350 Hz peaking (boxiness cleanup)
	presenceDB float64 // 3.2 kHz peaking (vocal / guitar presence)
	highDB     float64 // 9.5 kHz high shelf (air / sparkle)
}

func presetCurve(preset EQPreset, p MasteringParams) eqCurve {
	switch NormalizeEQPreset(preset) {
	case EQPresetCustom:
		b := ClampEQBands(p.CustomBands)
		return eqCurve{lowDB: b.LowDB, mudDB: b.MudDB, presenceDB: b.PresenceDB, highDB: b.HighDB}
	case EQPresetRock:
		return eqCurve{lowDB: 3.5, mudDB: -1.5, presenceDB: 2.0, highDB: 3.0}
	case EQPresetBass:
		return eqCurve{lowDB: 5.0, mudDB: -1.0, presenceDB: 0.5, highDB: 1.5}
	case EQPresetVocal:
		return eqCurve{lowDB: 1.0, mudDB: -1.5, presenceDB: 3.0, highDB: 2.0}
	case EQPresetJazz:
		return eqCurve{lowDB: 2.5, mudDB: -0.8, presenceDB: 1.0, highDB: 3.0}
	case EQPresetFlat:
		return eqCurve{lowDB: 0.0, mudDB: 0.0, presenceDB: 0.0, highDB: 0.0}
	default: // EQPresetAuto — rich hi-fi voicing (uses analyzed trims when available)
		lowDB := 3.5
		highDB := 3.0
		if p.HasStatic {
			// Boost analyzed warmth/air slightly so the enhancement is clearly audible even on loud CDs.
			lowDB = clamp(p.EQLowDB+1.5, 1.5, 4.5)
			highDB = clamp(p.EQHighDB+1.2, 1.2, 4.0)
		}
		return eqCurve{lowDB: lowDB, mudDB: -1.0, presenceDB: 0.8, highDB: highDB}
	}
}

// MasteringParams holds optional per-track static optimization parameters from whole-track analysis.
// When HasStatic is false, MasteringStreamer falls back to real-time adaptive normalization.
type MasteringParams struct {
	HasStatic   bool
	GainDB      float64
	EQLowDB     float64
	EQHighDB    float64
	Preset      EQPreset
	CustomBands EQBands
}

// MasteringStreamer applies real-time, pure-Go playback optimization:
//  1. 5-band mastering EQ (sub-rumble HPF + style preset or auto rich voicing)
//  2. Loudness normalization:
//     - Static per-track gain when whole-track analysis params are provided (zero pumping)
//     - Real-time noise-gated RMS follower otherwise
//  3. Soft-knee peak limiter (ceiling at -0.3 dBFS to prevent clipping)
//
// When enabled is false, samples pass through completely unmodified (bit-perfect bypass).
type MasteringStreamer struct {
	src        beep.Streamer
	enabled    *atomic.Bool
	params     *atomic.Pointer[MasteringParams]
	wasEnabled bool

	sampleRate float64
	filters    [5]biquad
	lastCurve  eqCurve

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
		lastCurve:   eqCurve{lowDB: 3.5, mudDB: -1.0, presenceDB: 0.8, highDB: 3.0},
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
	c := m.lastCurve
	m.filters[0] = newHighPassBiquad(rate, 28, 0.707)
	m.filters[1] = newLowShelfBiquad(rate, 95, c.lowDB, 0.707)
	m.filters[2] = newPeakingBiquad(rate, 350, c.mudDB, 1.2)
	m.filters[3] = newPeakingBiquad(rate, 3200, c.presenceDB, 1.2)
	m.filters[4] = newHighShelfBiquad(rate, 9500, c.highDB, 0.707)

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

	// Update 5-band EQ coefficients if preset or per-track curve changed.
	c := presetCurve(p.Preset, p)
	if c != m.lastCurve {
		m.filters[1] = newLowShelfBiquad(m.sampleRate, 95, c.lowDB, 0.707)
		m.filters[2] = newPeakingBiquad(m.sampleRate, 350, c.mudDB, 1.2)
		m.filters[3] = newPeakingBiquad(m.sampleRate, 3200, c.presenceDB, 1.2)
		m.filters[4] = newHighShelfBiquad(m.sampleRate, 9500, c.highDB, 0.707)
		m.lastCurve = c
	}

	staticGain := 1.0
	if p.HasStatic {
		// Never attenuate heavily on already-loud CDs so Optimize stays full and punchy.
		staticGain = dbToLinear(clamp(p.GainDB, -1.5, maxGainDB))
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
