//go:build !linux

package player

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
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
}

func NewBeepBackend(sampleRate int, _ string) (*BeepBackend, error) {
	if sampleRate <= 0 {
		sampleRate = 44100
	}
	sr := beep.SampleRate(sampleRate)
	if err := speaker.Init(sr, sr.N(time.Second/10)); err != nil {
		return nil, fmt.Errorf("init speaker: %w", err)
	}
	return &BeepBackend{sampleRate: sr}, nil
}

func (b *BeepBackend) Play(filePath string, vol float64, onFinished func()) (int64, error) {
	b.Stop()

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

	b.mu.Lock()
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
