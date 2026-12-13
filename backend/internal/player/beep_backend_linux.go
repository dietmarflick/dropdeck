//go:build linux

package player

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
	"unsafe"

	"github.com/ebitengine/purego"
	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/effects"
)

const (
	sndPCMStreamPlayback      = 0
	sndPCMFormatS16LE         = 2
	sndPCMAccessRWInterleaved = 3
)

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
	alsa       *alsaLib
	pcm        uintptr
	sampleRate beep.SampleRate

	mu       sync.Mutex
	file     *os.File
	streamer beep.StreamSeekCloser
	format   beep.Format
	ctrl     *beep.Ctrl
	volume   *effects.Volume
	stopCh   chan struct{}
	doneCh   chan struct{}
}

func NewBeepBackend(sampleRate int, device string) (*BeepBackend, error) {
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
	var pcm uintptr
	if rc := lib.sndPCMOpen(&pcm, device, sndPCMStreamPlayback, 0); rc < 0 {
		return nil, fmt.Errorf("snd_pcm_open(%q) failed: %d", device, rc)
	}
	if rc := lib.sndPCMSetPars(pcm, sndPCMFormatS16LE, sndPCMAccessRWInterleaved, 2, uint32(sampleRate), 1, 100000); rc < 0 {
		lib.sndPCMClose(pcm)
		return nil, fmt.Errorf("snd_pcm_set_params failed: %d", rc)
	}
	return &BeepBackend{
		alsa:       lib,
		pcm:        pcm,
		sampleRate: beep.SampleRate(sampleRate),
	}, nil
}

func (b *BeepBackend) Play(filePath string, vol float64, onFinished func()) (int64, error) {
	_ = b.Stop()

	f, err := os.Open(filePath)
	if err != nil {
		return 0, fmt.Errorf("open audio file: %w", err)
	}

	streamer, format, err := decodeAudio(f, filepath.Ext(filePath))
	if err != nil {
		f.Close()
		return 0, err
	}

	var src beep.Streamer = streamer
	if format.SampleRate != b.sampleRate {
		src = beep.Resample(4, format.SampleRate, b.sampleRate, streamer)
	}

	ctrl := &beep.Ctrl{Streamer: src, Paused: false}
	gain, silent := volumeToGain(vol)
	volFx := &effects.Volume{
		Streamer: ctrl,
		Base:     2,
		Volume:   gain,
		Silent:   silent,
	}

	stopCh := make(chan struct{})
	doneCh := make(chan struct{})

	b.mu.Lock()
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

func (b *BeepBackend) streamLoop(src beep.Streamer, stopCh, doneCh chan struct{}, onFinished func()) {
	defer close(doneCh)
	const frames = 1024
	samples := make([][2]float64, frames)
	pcmBuf := make([]int16, frames*2)

	for {
		select {
		case <-stopCh:
			return
		default:
		}

		b.mu.Lock()
		n, ok := src.Stream(samples)
		b.mu.Unlock()

		if n > 0 {
			for i := 0; i < n; i++ {
				pcmBuf[i*2] = floatToInt16(samples[i][0])
				pcmBuf[i*2+1] = floatToInt16(samples[i][1])
			}
			offset := 0
			for offset < n {
				select {
				case <-stopCh:
					return
				default:
				}
				written := b.alsa.sndPCMWritei(b.pcm, unsafe.Pointer(&pcmBuf[offset*2]), uint64(n-offset))
				if written < 0 {
					b.alsa.sndPCMPrepare(b.pcm)
					written = b.alsa.sndPCMWritei(b.pcm, unsafe.Pointer(&pcmBuf[offset*2]), uint64(n-offset))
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

	if b.pcm != 0 {
		b.alsa.sndPCMDrop(b.pcm)
		b.alsa.sndPCMPrepare(b.pcm)
	}

	b.mu.Lock()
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

func (b *BeepBackend) SetVolume(vol float64) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.volume != nil {
		gain, silent := volumeToGain(vol)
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
	if b.pcm != 0 {
		b.alsa.sndPCMClose(b.pcm)
		b.pcm = 0
	}
	return nil
}
