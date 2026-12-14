package player

import (
	"bufio"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/gopxl/beep/v2"
)

const ffmpegStreamSampleRate = 44100

var ffmpegStreamDurationRe = regexp.MustCompile(`Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)`)

// ffmpegStreamer decodes .opus and .m4a files via an external ffmpeg subprocess
// into 44.1kHz stereo S16LE PCM without requiring CGO.
type ffmpegStreamer struct {
	filePath     string
	ffmpegPath   string
	format       beep.Format
	totalSamples int

	mu     sync.Mutex
	cmd    *exec.Cmd
	stdout io.ReadCloser
	reader *bufio.Reader
	pos    int
	closed bool
	err    error
	pcmBuf []byte
}

func openFFmpegStream(filePath, ffmpegPath string) (beep.StreamSeekCloser, beep.Format, error) {
	if strings.TrimSpace(ffmpegPath) == "" {
		ffmpegPath = "ffmpeg"
	}
	if _, err := exec.LookPath(ffmpegPath); err != nil {
		return nil, beep.Format{}, fmt.Errorf("ffmpeg unavailable for %s playback: %w", filepath.Ext(filePath), err)
	}

	durMs := probeMediaDurationMs(ffmpegPath, filePath)
	totalSamples := 0
	if durMs > 0 {
		totalSamples = int((durMs * ffmpegStreamSampleRate) / 1000)
	}

	format := beep.Format{
		SampleRate:  beep.SampleRate(ffmpegStreamSampleRate),
		NumChannels: 2,
		Precision:   2,
	}

	s := &ffmpegStreamer{
		filePath:     filePath,
		ffmpegPath:   ffmpegPath,
		format:       format,
		totalSamples: totalSamples,
	}
	if err := s.startFromLocked(0); err != nil {
		return nil, beep.Format{}, err
	}
	return s, format, nil
}

func (s *ffmpegStreamer) startFromLocked(samplePos int) error {
	s.stopProcessLocked()

	args := []string{"-v", "error"}
	if samplePos > 0 {
		sec := float64(samplePos) / float64(ffmpegStreamSampleRate)
		args = append(args, "-ss", fmt.Sprintf("%.6f", sec))
	}
	args = append(args,
		"-i", s.filePath,
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-ar", strconv.Itoa(ffmpegStreamSampleRate),
		"-ac", "2",
		"pipe:1",
	)

	cmd := exec.Command(s.ffmpegPath, args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return fmt.Errorf("ffmpeg stdout pipe: %w", err)
	}
	if err := cmd.Start(); err != nil {
		stdout.Close()
		return fmt.Errorf("start ffmpeg: %w", err)
	}

	s.cmd = cmd
	s.stdout = stdout
	s.reader = bufio.NewReaderSize(stdout, 32*1024)
	s.pos = samplePos
	return nil
}

func (s *ffmpegStreamer) stopProcessLocked() {
	if s.stdout != nil {
		_ = s.stdout.Close()
		s.stdout = nil
	}
	if s.cmd != nil {
		if s.cmd.Process != nil {
			_ = s.cmd.Process.Kill()
		}
		_ = s.cmd.Wait()
		s.cmd = nil
	}
	s.reader = nil
}

func (s *ffmpegStreamer) Stream(samples [][2]float64) (int, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if s.closed || s.reader == nil || len(samples) == 0 {
		return 0, false
	}

	neededBytes := len(samples) * 4
	if cap(s.pcmBuf) < neededBytes {
		s.pcmBuf = make([]byte, neededBytes)
	}
	buf := s.pcmBuf[:neededBytes]

	readBytes, err := io.ReadFull(s.reader, buf)
	frames := readBytes / 4
	for i := 0; i < frames; i++ {
		off := i * 4
		left := int16(binary.LittleEndian.Uint16(buf[off : off+2]))
		right := int16(binary.LittleEndian.Uint16(buf[off+2 : off+4]))
		samples[i][0] = float64(left) / 32768.0
		samples[i][1] = float64(right) / 32768.0
	}
	s.pos += frames

	if err != nil {
		if err != io.EOF && err != io.ErrUnexpectedEOF {
			s.err = err
		}
		s.stopProcessLocked()
		return frames, false
	}
	return frames, true
}

func (s *ffmpegStreamer) Err() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.err
}

func (s *ffmpegStreamer) Len() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.totalSamples > s.pos {
		return s.totalSamples
	}
	return s.pos
}

func (s *ffmpegStreamer) Position() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.pos
}

func (s *ffmpegStreamer) Seek(p int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return nil
	}
	if p < 0 {
		p = 0
	}
	if s.totalSamples > 0 && p > s.totalSamples {
		p = s.totalSamples
	}
	return s.startFromLocked(p)
}

func (s *ffmpegStreamer) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return nil
	}
	s.closed = true
	s.stopProcessLocked()
	return nil
}

func probeMediaDurationMs(ffmpegPath, filePath string) int64 {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	ffprobeBin := "ffprobe"
	if ffmpegPath != "" && ffmpegPath != "ffmpeg" {
		dir := filepath.Dir(ffmpegPath)
		base := strings.ToLower(filepath.Base(ffmpegPath))
		if strings.HasSuffix(base, ".exe") {
			ffprobeBin = filepath.Join(dir, "ffprobe.exe")
		} else {
			ffprobeBin = filepath.Join(dir, "ffprobe")
		}
		if _, err := os.Stat(ffprobeBin); err != nil {
			ffprobeBin = "ffprobe"
		}
	}

	if out, err := exec.CommandContext(
		ctx, ffprobeBin,
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		filePath,
	).Output(); err == nil {
		if sec, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64); err == nil && sec > 0 {
			return int64(sec * 1000)
		}
	}

	out, _ := exec.CommandContext(ctx, ffmpegPath, "-i", filePath).CombinedOutput()
	if m := ffmpegStreamDurationRe.FindStringSubmatch(string(out)); len(m) == 4 {
		h, _ := strconv.Atoi(m[1])
		min, _ := strconv.Atoi(m[2])
		sec, _ := strconv.ParseFloat(m[3], 64)
		totalSec := float64(h*3600+min*60) + sec
		if totalSec > 0 {
			return int64(totalSec * 1000)
		}
	}
	return 0
}
