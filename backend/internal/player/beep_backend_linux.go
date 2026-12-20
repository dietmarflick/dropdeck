//go:build linux

package player

import (
	"fmt"
	"log"
	"os"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/ebitengine/purego"
	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/effects"
)

const (
	sndPCMStreamPlayback      = 0
	sndPCMFormatS16LE         = 2
	sndPCMFormatS32LE         = 10
	sndPCMAccessRWInterleaved = 3
	alsaLatencyUs             = 100000
	alsaFallbackResampleQual  = 6
)

type pcmCandidate struct {
	format       int32
	rate         uint32
	softResample int32
}

func pcmCandidates(targetRate, defaultRate uint32) []pcmCandidate {
	var out []pcmCandidate
	addRate := func(rate uint32) {
		if rate == 0 {
			return
		}
		out = append(out,
			pcmCandidate{format: sndPCMFormatS32LE, rate: rate, softResample: 0},
			pcmCandidate{format: sndPCMFormatS32LE, rate: rate, softResample: 1},
			pcmCandidate{format: sndPCMFormatS16LE, rate: rate, softResample: 0},
			pcmCandidate{format: sndPCMFormatS16LE, rate: rate, softResample: 1},
		)
	}
	addRate(targetRate)
	if defaultRate != targetRate {
		addRate(defaultRate)
	}
	return out
}

func alsaFormatName(format int32) string {
	switch format {
	case sndPCMFormatS32LE:
		return "S32_LE"
	case sndPCMFormatS16LE:
		return "S16_LE"
	default:
		return fmt.Sprintf("fmt(%d)", format)
	}
}

type alsaLib struct {
	handle        uintptr
	sndPCMOpen    func(pcm *uintptr, name string, stream int32, mode int32) int32
	sndPCMSetPars func(pcm uintptr, format int32, access int32, channels uint32, rate uint32, softResample int32, latency uint32) int32
	sndPCMWritei  func(pcm uintptr, buffer unsafe.Pointer, size uint64) int64
	sndPCMPrepare func(pcm uintptr) int32
	sndPCMDrop    func(pcm uintptr) int32
	sndPCMClose   func(pcm uintptr) int32
}

func loadALSA() (*alsaLib, error) {
	h, err := purego.Dlopen("libasound.so.2", purego.RTLD_NOW|purego.RTLD_GLOBAL)
	if err != nil {
		return nil, fmt.Errorf("dlopen libasound.so.2: %w", err)
	}
	lib := &alsaLib{handle: h}
	purego.RegisterLibFunc(&lib.sndPCMOpen, h, "snd_pcm_open")
	purego.RegisterLibFunc(&lib.sndPCMSetPars, h, "snd_pcm_set_params")
	purego.RegisterLibFunc(&lib.sndPCMWritei, h, "snd_pcm_writei")
	purego.RegisterLibFunc(&lib.sndPCMPrepare, h, "snd_pcm_prepare")
	purego.RegisterLibFunc(&lib.sndPCMDrop, h, "snd_pcm_drop")
	purego.RegisterLibFunc(&lib.sndPCMClose, h, "snd_pcm_close")
	return lib, nil
}

// BeepBackend implements AudioBackend on Linux using beep/v2 decoders + purego ALSA (zero CGO).
type BeepBackend struct {
	alsa        *alsaLib
	device      string
	defaultRate beep.SampleRate
	pcm         uintptr
	pcmFormat   int32
	sampleRate  beep.SampleRate
	mixer       *alsaMixer

	mu       sync.Mutex
	file     *os.File
	streamer beep.StreamSeekCloser
	format   beep.Format
	ctrl     *beep.Ctrl
	volume   *effects.Volume
	optimize atomic.Bool
	mparams  atomic.Pointer[MasteringParams]
	stopCh   chan struct{}
	doneCh   chan struct{}

	nextFile       *os.File
	nextStreamer   beep.StreamSeekCloser
	nextFormat     beep.Format
	nextSrc        beep.Streamer
	nextOnAdvanced func(int64)
}

func configurePCMParams(lib *alsaLib, pcm uintptr, targetRate, defaultRate uint32) (pcmCandidate, error) {
	var lastErr int32
	for _, c := range pcmCandidates(targetRate, defaultRate) {
		if rc := lib.sndPCMSetPars(pcm, c.format, sndPCMAccessRWInterleaved, 2, c.rate, c.softResample, alsaLatencyUs); rc >= 0 {
			return c, nil
		} else {
			lastErr = rc
		}
	}
	return pcmCandidate{}, fmt.Errorf("snd_pcm_set_params failed: %d", lastErr)
}

func (b *BeepBackend) closePCM() {
	if b.pcm != 0 {
		if b.alsa.sndPCMDrop != nil {
			b.alsa.sndPCMDrop(b.pcm)
		}
		if b.alsa.sndPCMClose != nil {
			b.alsa.sndPCMClose(b.pcm)
		}
		b.pcm = 0
	}
}

func (b *BeepBackend) reconfigurePCM(targetRate uint32) error {
	b.closePCM()
	var pcm uintptr
	if rc := b.alsa.sndPCMOpen(&pcm, b.device, sndPCMStreamPlayback, 0); rc < 0 {
		return fmt.Errorf("snd_pcm_open(%q) failed: %d", b.device, rc)
	}
	chosen, err := configurePCMParams(b.alsa, pcm, targetRate, uint32(b.defaultRate))
	if err != nil {
		b.alsa.sndPCMClose(pcm)
		return err
	}
	b.pcm = pcm
	b.pcmFormat = chosen.format
	b.sampleRate = beep.SampleRate(chosen.rate)
	log.Printf("ALSA output configured: device=%s format=%s rate=%dHz soft_resample=%d", b.device, alsaFormatName(chosen.format), chosen.rate, chosen.softResample)
	return nil
}

func NewBeepBackend(sampleRate int, device, mixerName string) (*BeepBackend, error) {
	if sampleRate <= 0 {
		sampleRate = 44100
	}
	if device == "" {
		device = "default"
	}
	lib, err := loadALSA()
	if err != nil {
		return nil, err
	}
	b := &BeepBackend{
		alsa:        lib,
		device:      device,
		defaultRate: beep.SampleRate(sampleRate),
		mixer:       newALSAMixer(device, mixerName),
	}
	// Probe the ALSA device on startup, then immediately release it so other
	// exclusive-mode players (e.g. Raspotify) can use the DAC while DropDeck is idle.
	if err := b.reconfigurePCM(uint32(sampleRate)); err != nil {
		return nil, err
	}
	b.closePCM()
	return b, nil
}

// InitialVolume returns the current ALSA hardware mixer volume if available.
func (b *BeepBackend) InitialVolume() (float64, bool) {
	return b.mixer.GetVolume()
}

// SetOptimize enables or disables real-time playback optimization (EQ + normalization + limiter).
func (b *BeepBackend) SetOptimize(enabled bool) {
	b.optimize.Store(enabled)
}

// SetMasteringParams updates optional static whole-track optimization parameters.
func (b *BeepBackend) SetMasteringParams(params MasteringParams) {
	p := params
	b.mparams.Store(&p)
}

func (b *BeepBackend) Play(filePath string, vol float64, onFinished func()) (int64, error) {
	_ = b.Stop()

	streamer, format, f, err := openAudioStream(filePath)
	if err != nil {
		return 0, err
	}

	if b.pcm == 0 || (format.SampleRate > 0 && format.SampleRate != b.sampleRate) {
		targetRate := uint32(b.defaultRate)
		if format.SampleRate > 0 {
			targetRate = uint32(format.SampleRate)
		}
		if err := b.reconfigurePCM(targetRate); err != nil {
			_ = streamer.Close()
			if f != nil {
				_ = f.Close()
			}
			return 0, err
		}
	}

	var src beep.Streamer = streamer
	if format.SampleRate > 0 && format.SampleRate != b.sampleRate {
		src = beep.Resample(alsaFallbackResampleQual, format.SampleRate, b.sampleRate, streamer)
	}

	ctrl := &beep.Ctrl{Streamer: src, Paused: false}
	mastered := NewMasteringStreamer(ctrl, b.sampleRate, &b.optimize, &b.mparams)
	gain, silent := b.effectiveGain(vol)
	volFx := &effects.Volume{
		Streamer: mastered,
		Base:     2,
		Volume:   gain,
		Silent:   silent,
	}

	stopCh := make(chan struct{})
	doneCh := make(chan struct{})

	b.mu.Lock()
	b.clearNextLocked()
	b.file = f
	b.streamer = streamer
	b.format = format
	b.ctrl = ctrl
	b.volume = volFx
	b.stopCh = stopCh
	b.doneCh = doneCh
	b.mu.Unlock()

	go b.streamLoop(volFx, stopCh, doneCh, onFinished)

	if format.SampleRate > 0 && streamer.Len() > 0 {
		return format.SampleRate.D(streamer.Len()).Milliseconds(), nil
	}
	return 0, nil
}

func (b *BeepBackend) PrepareNext(filePath string, onAdvanced func(int64)) error {
	streamer, format, f, err := openAudioStream(filePath)
	if err != nil {
		return err
	}

	var src beep.Streamer = streamer
	if format.SampleRate != b.sampleRate {
		src = beep.Resample(alsaFallbackResampleQual, format.SampleRate, b.sampleRate, streamer)
	}

	b.mu.Lock()
	b.clearNextLocked()
	b.nextFile = f
	b.nextStreamer = streamer
	b.nextFormat = format
	b.nextSrc = src
	b.nextOnAdvanced = onAdvanced
	b.mu.Unlock()
	return nil
}

func (b *BeepBackend) ClearNext() {
	b.mu.Lock()
	b.clearNextLocked()
	b.mu.Unlock()
}

func (b *BeepBackend) clearNextLocked() {
	if b.nextStreamer != nil {
		_ = b.nextStreamer.Close()
		b.nextStreamer = nil
	}
	if b.nextFile != nil {
		_ = b.nextFile.Close()
		b.nextFile = nil
	}
	b.nextSrc = nil
	b.nextOnAdvanced = nil
}

func (b *BeepBackend) streamLoop(src beep.Streamer, stopCh, doneCh chan struct{}, onFinished func()) {
	defer close(doneCh)
	const frames = 1024
	samples := make([][2]float64, frames)
	pcmFormat := b.pcmFormat
	var pcmBuf16 []int16
	var pcmBuf32 []int32
	if pcmFormat == sndPCMFormatS32LE {
		pcmBuf32 = make([]int32, frames*2)
	} else {
		pcmBuf16 = make([]int16, frames*2)
	}

	for {
		select {
		case <-stopCh:
			return
		default:
		}

		b.mu.Lock()
		n, ok := src.Stream(samples)
		var advancedCb func(int64)
		var advancedDurMs int64
		if !ok && b.nextSrc != nil && b.ctrl != nil {
			// Gapless transition: swap active streamer to preloaded next track without dropping ALSA.
			oldStreamer := b.streamer
			oldFile := b.file
			b.streamer = b.nextStreamer
			b.file = b.nextFile
			b.format = b.nextFormat
			b.ctrl.Streamer = b.nextSrc
			advancedCb = b.nextOnAdvanced
			if b.format.SampleRate > 0 && b.streamer.Len() > 0 {
				advancedDurMs = b.format.SampleRate.D(b.streamer.Len()).Milliseconds()
			}
			b.nextStreamer = nil
			b.nextFile = nil
			b.nextSrc = nil
			b.nextOnAdvanced = nil

			if n < len(samples) {
				n2, ok2 := src.Stream(samples[n:])
				n += n2
				ok = ok2
			} else {
				ok = true
			}
			if oldStreamer != nil {
				_ = oldStreamer.Close()
			}
			if oldFile != nil {
				_ = oldFile.Close()
			}
		}
		b.mu.Unlock()

		if advancedCb != nil {
			go advancedCb(advancedDurMs)
		}

		if n > 0 {
			if pcmFormat == sndPCMFormatS32LE {
				for i := 0; i < n; i++ {
					pcmBuf32[i*2] = floatToInt32(samples[i][0])
					pcmBuf32[i*2+1] = floatToInt32(samples[i][1])
				}
			} else {
				for i := 0; i < n; i++ {
					pcmBuf16[i*2] = floatToInt16(samples[i][0])
					pcmBuf16[i*2+1] = floatToInt16(samples[i][1])
				}
			}
			offset := 0
			for offset < n {
				select {
				case <-stopCh:
					return
				default:
				}
				var bufPtr unsafe.Pointer
				if pcmFormat == sndPCMFormatS32LE {
					bufPtr = unsafe.Pointer(&pcmBuf32[offset*2])
				} else {
					bufPtr = unsafe.Pointer(&pcmBuf16[offset*2])
				}
				written := b.alsa.sndPCMWritei(b.pcm, bufPtr, uint64(n-offset))
				if written < 0 {
					b.alsa.sndPCMPrepare(b.pcm)
					written = b.alsa.sndPCMWritei(b.pcm, bufPtr, uint64(n-offset))
					if written <= 0 {
						break
					}
				} else if written == 0 {
					break
				}
				offset += int(written)
			}
		}

		if !ok {
			if onFinished != nil {
				// Run asynchronously so onFinished can call Play/Stop without deadlocking on doneCh.
				go onFinished()
			}
			return
		}
	}
}

func floatToInt16(v float64) int16 {
	if v > 1 {
		v = 1
	} else if v < -1 {
		v = -1
	}
	return int16(v * 32767)
}

func floatToInt32(v float64) int32 {
	if v > 1 {
		v = 1
	} else if v < -1 {
		v = -1
	}
	return int32(v * 2147483647)
}

func (b *BeepBackend) Pause() error {
	b.mu.Lock()
	if b.ctrl != nil {
		b.ctrl.Paused = true
	}
	b.mu.Unlock()
	return nil
}

func (b *BeepBackend) Resume() error {
	b.mu.Lock()
	if b.ctrl != nil {
		b.ctrl.Paused = false
	}
	b.mu.Unlock()
	return nil
}

func (b *BeepBackend) Stop() error {
	b.mu.Lock()
	stopCh := b.stopCh
	doneCh := b.doneCh
	b.stopCh = nil
	b.doneCh = nil
	b.mu.Unlock()

	if stopCh != nil {
		close(stopCh)
	}
	if doneCh != nil {
		<-doneCh
	}

	b.closePCM()

	b.mu.Lock()
	b.clearNextLocked()
	if b.streamer != nil {
		_ = b.streamer.Close()
		b.streamer = nil
	}
	if b.file != nil {
		_ = b.file.Close()
		b.file = nil
	}
	b.ctrl = nil
	b.volume = nil
	b.mu.Unlock()
	return nil
}

func (b *BeepBackend) SeekTo(positionMs int64) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.streamer == nil || b.format.SampleRate <= 0 {
		return nil
	}
	target := b.format.SampleRate.N(time.Duration(positionMs) * time.Millisecond)
	if target < 0 {
		target = 0
	}
	if max := b.streamer.Len() - 1; max >= 0 && target > max {
		target = max
	}
	return b.streamer.Seek(target)
}

func (b *BeepBackend) effectiveGain(vol float64) (float64, bool) {
	if b.mixer != nil && b.mixer.SetVolume(vol) {
		return 0, vol <= 0.001
	}
	return volumeToGain(vol)
}

func (b *BeepBackend) SetVolume(vol float64) error {
	gain, silent := b.effectiveGain(vol)
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.volume != nil {
		b.volume.Volume = gain
		b.volume.Silent = silent
	}
	return nil
}

func (b *BeepBackend) PositionMs() int64 {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.streamer == nil || b.format.SampleRate <= 0 {
		return 0
	}
	return b.format.SampleRate.D(b.streamer.Position()).Milliseconds()
}

func (b *BeepBackend) Close() error {
	_ = b.Stop()
	b.closePCM()
	return nil
}
