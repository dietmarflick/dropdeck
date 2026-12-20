//go:build !linux

package player

import (
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/effects"
	"github.com/gopxl/beep/v2/speaker"
)

// BeepBackend implements AudioBackend using gopxl/beep/v2 and speaker (pure Go on Windows/macOS).
type BeepBackend struct {
	sampleRate beep.SampleRate

	mu       sync.Mutex
	file     *os.File
	streamer beep.StreamSeekCloser
	format   beep.Format
	ctrl     *beep.Ctrl
	volume   *effects.Volume
	optimize atomic.Bool
	mparams  atomic.Pointer[MasteringParams]

	nextFile       *os.File
	nextStreamer   beep.StreamSeekCloser
	nextFormat     beep.Format
	nextSrc        beep.Streamer
	nextOnAdvanced func(int64)
}

type gaplessStreamer struct {
	backend *BeepBackend
	active  beep.Streamer
}

func (g *gaplessStreamer) Stream(samples [][2]float64) (int, bool) {
	if g.active == nil {
		return 0, false
	}
	n, ok := g.active.Stream(samples)
	if ok {
		return n, true
	}

	g.backend.mu.Lock()
	if g.backend.nextSrc == nil {
		g.backend.mu.Unlock()
		return n, false
	}
	oldStreamer := g.backend.streamer
	oldFile := g.backend.file
	g.backend.streamer = g.backend.nextStreamer
	g.backend.file = g.backend.nextFile
	g.backend.format = g.backend.nextFormat
	g.active = g.backend.nextSrc
	cb := g.backend.nextOnAdvanced
	var durMs int64
	if g.backend.format.SampleRate > 0 && g.backend.streamer.Len() > 0 {
		durMs = g.backend.format.SampleRate.D(g.backend.streamer.Len()).Milliseconds()
	}
	g.backend.nextStreamer = nil
	g.backend.nextFile = nil
	g.backend.nextSrc = nil
	g.backend.nextOnAdvanced = nil
	g.backend.mu.Unlock()

	if oldStreamer != nil {
		_ = oldStreamer.Close()
	}
	if oldFile != nil {
		_ = oldFile.Close()
	}
	if cb != nil {
		go cb(durMs)
	}

	if n < len(samples) {
		n2, ok2 := g.active.Stream(samples[n:])
		return n + n2, ok2
	}
	return n, true
}

func (g *gaplessStreamer) Err() error {
	if g.active != nil {
		return g.active.Err()
	}
	return nil
}

func NewBeepBackend(sampleRate int, _, _ string) (*BeepBackend, error) {
	if sampleRate <= 0 {
		sampleRate = 44100
	}
	sr := beep.SampleRate(sampleRate)
	if err := speaker.Init(sr, sr.N(time.Second/10)); err != nil {
		return nil, fmt.Errorf("init speaker: %w", err)
	}
	return &BeepBackend{sampleRate: sr}, nil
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
	b.Stop()

	streamer, format, f, err := openAudioStream(filePath)
	if err != nil {
		return 0, err
	}

	var src beep.Streamer = streamer
	if format.SampleRate != b.sampleRate {
		src = beep.Resample(4, format.SampleRate, b.sampleRate, streamer)
	}

	ctrl := &beep.Ctrl{Streamer: &gaplessStreamer{backend: b, active: src}, Paused: false}
	mastered := NewMasteringStreamer(ctrl, b.sampleRate, &b.optimize, &b.mparams)
	gain, silent := volumeToGain(vol)
	volFx := &effects.Volume{
		Streamer: mastered,
		Base:     2,
		Volume:   gain,
		Silent:   silent,
	}

	b.mu.Lock()
	b.clearNextLocked()
	b.file = f
	b.streamer = streamer
	b.format = format
	b.ctrl = ctrl
	b.volume = volFx
	b.mu.Unlock()

	speaker.Play(beep.Seq(volFx, beep.Callback(func() {
		if onFinished != nil {
			// Run asynchronously because beep.Callback executes while speaker.Lock() is held.
			go onFinished()
		}
	})))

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
		src = beep.Resample(4, format.SampleRate, b.sampleRate, streamer)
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

func (b *BeepBackend) Pause() error {
	b.mu.Lock()
	ctrl := b.ctrl
	b.mu.Unlock()
	if ctrl != nil {
		speaker.Lock()
		ctrl.Paused = true
		speaker.Unlock()
	}
	return nil
}

func (b *BeepBackend) Resume() error {
	b.mu.Lock()
	ctrl := b.ctrl
	b.mu.Unlock()
	if ctrl != nil {
		speaker.Lock()
		ctrl.Paused = false
		speaker.Unlock()
	}
	return nil
}

func (b *BeepBackend) Stop() error {
	speaker.Clear()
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
	streamer := b.streamer
	format := b.format
	b.mu.Unlock()
	if streamer == nil || format.SampleRate <= 0 {
		return nil
	}

	target := format.SampleRate.N(time.Duration(positionMs) * time.Millisecond)
	if target < 0 {
		target = 0
	}
	if max := streamer.Len() - 1; max >= 0 && target > max {
		target = max
	}

	speaker.Lock()
	err := streamer.Seek(target)
	speaker.Unlock()
	return err
}

func (b *BeepBackend) SetVolume(vol float64) error {
	b.mu.Lock()
	volFx := b.volume
	b.mu.Unlock()
	if volFx != nil {
		gain, silent := volumeToGain(vol)
		speaker.Lock()
		volFx.Volume = gain
		volFx.Silent = silent
		speaker.Unlock()
	}
	return nil
}

func (b *BeepBackend) PositionMs() int64 {
	b.mu.Lock()
	streamer := b.streamer
	format := b.format
	b.mu.Unlock()
	if streamer == nil || format.SampleRate <= 0 {
		return 0
	}
	speaker.Lock()
	pos := streamer.Position()
	speaker.Unlock()
	return format.SampleRate.D(pos).Milliseconds()
}

func (b *BeepBackend) Close() error {
	return b.Stop()
}
