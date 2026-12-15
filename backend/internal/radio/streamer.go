package radio

import (
	"bufio"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os/exec"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/gopxl/beep/v2"
	"github.com/gopxl/beep/v2/flac"
	"github.com/gopxl/beep/v2/mp3"
	"github.com/gopxl/beep/v2/vorbis"
)

const (
	radioSampleRate     = 44100
	ringBufferSeconds   = 3
	startupWaitTimeout  = 8 * time.Second
	streamStallTimeout  = 15 * time.Second
	maxStreamReconnects = 5
)

type pcmRingBuffer struct {
	mu     sync.Mutex
	buf    [][2]float64
	head   int
	count  int
	closed bool
	eof    bool
	err    error
	notify chan struct{}
}

func newPCMRingBuffer(capacityFrames int) *pcmRingBuffer {
	return &pcmRingBuffer{
		buf:    make([][2]float64, capacityFrames),
		notify: make(chan struct{}, 1),
	}
}

func (r *pcmRingBuffer) signal() {
	select {
	case r.notify <- struct{}{}:
	default:
	}
}

func (r *pcmRingBuffer) push(ctx context.Context, frames [][2]float64) bool {
	offset := 0
	for offset < len(frames) {
		r.mu.Lock()
		if r.closed {
			r.mu.Unlock()
			return false
		}
		capLen := len(r.buf)
		free := capLen - r.count
		if free > 0 {
			toWrite := len(frames) - offset
			if toWrite > free {
				toWrite = free
			}
			tail := (r.head + r.count) % capLen
			first := capLen - tail
			if first > toWrite {
				first = toWrite
			}
			copy(r.buf[tail:tail+first], frames[offset:offset+first])
			if toWrite > first {
				copy(r.buf[0:toWrite-first], frames[offset+first:offset+toWrite])
			}
			r.count += toWrite
			offset += toWrite
			r.mu.Unlock()
			continue
		}
		r.mu.Unlock()

		select {
		case <-ctx.Done():
			return false
		case <-r.notify:
		case <-time.After(15 * time.Millisecond):
		}
	}
	return true
}

func (r *pcmRingBuffer) pop(out [][2]float64) (n int, eof bool, err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return 0, true, r.err
	}
	if r.count == 0 {
		return 0, r.eof, r.err
	}
	toRead := len(out)
	if toRead > r.count {
		toRead = r.count
	}
	capLen := len(r.buf)
	first := capLen - r.head
	if first > toRead {
		first = toRead
	}
	copy(out[:first], r.buf[r.head:r.head+first])
	if toRead > first {
		copy(out[first:toRead], r.buf[0:toRead-first])
	}
	r.head = (r.head + toRead) % capLen
	r.count -= toRead
	r.signal()
	return toRead, false, nil
}

func (r *pcmRingBuffer) markFinished(err error) {
	r.mu.Lock()
	r.eof = true
	if err != nil && r.err == nil {
		r.err = err
	}
	r.mu.Unlock()
	r.signal()
}

func (r *pcmRingBuffer) close() {
	r.mu.Lock()
	r.closed = true
	r.eof = true
	r.mu.Unlock()
	r.signal()
}

// liveRadioStreamer implements beep.StreamSeekCloser over an HTTP(S)/ICY/HLS radio stream.
// A background goroutine fills a non-blocking PCM ring buffer so network stalls never block Stop()/Close().
type liveRadioStreamer struct {
	streamURL  string
	ffmpegPath string
	httpClient *http.Client
	onTitle    func(string)

	ctx    context.Context
	cancel context.CancelFunc
	ring   *pcmRingBuffer

	mu           sync.Mutex
	format       beep.Format
	pos          int
	closed       bool
	underrunFrom time.Time
	done         chan struct{}
}

type startupResult struct {
	format beep.Format
	err    error
}

// OpenLiveStream connects to streamURL and returns a ready-to-stream beep.StreamSeekCloser.
func OpenLiveStream(
	ctx context.Context,
	streamURL string,
	ffmpegPath string,
	httpClient *http.Client,
	onTitle func(string),
) (beep.StreamSeekCloser, beep.Format, error) {
	if _, err := ValidateStreamURL(streamURL); err != nil {
		return nil, beep.Format{}, err
	}
	if httpClient == nil {
		httpClient = &http.Client{}
	}
	if strings.TrimSpace(ffmpegPath) == "" {
		ffmpegPath = "ffmpeg"
	}

	resolvedURL, isHLS, err := resolveStreamURL(ctx, httpClient, streamURL)
	if err != nil {
		return nil, beep.Format{}, err
	}

	_, ffErr := exec.LookPath(ffmpegPath)
	hasFFmpeg := ffErr == nil

	runCtx, cancel := context.WithCancel(context.Background())
	s := &liveRadioStreamer{
		streamURL:  resolvedURL,
		ffmpegPath: ffmpegPath,
		httpClient: httpClient,
		onTitle:    onTitle,
		ctx:        runCtx,
		cancel:     cancel,
		ring:       newPCMRingBuffer(radioSampleRate * ringBufferSeconds),
		done:       make(chan struct{}),
	}

	readyCh := make(chan startupResult, 1)
	go s.runProducer(isHLS, hasFFmpeg, readyCh)

	waitTimer := time.NewTimer(startupWaitTimeout)
	defer waitTimer.Stop()

	select {
	case res := <-readyCh:
		if res.err != nil {
			_ = s.Close()
			return nil, beep.Format{}, res.err
		}
		s.mu.Lock()
		s.format = res.format
		s.mu.Unlock()
		return s, res.format, nil
	case <-ctx.Done():
		_ = s.Close()
		return nil, beep.Format{}, ctx.Err()
	case <-waitTimer.C:
		_ = s.Close()
		return nil, beep.Format{}, fmt.Errorf("timed out waiting for radio stream audio")
	}
}

func (s *liveRadioStreamer) runProducer(isHLS, hasFFmpeg bool, readyCh chan<- startupResult) {
	defer close(s.done)

	signaledReady := false
	signalReady := func(format beep.Format, err error) {
		if signaledReady {
			return
		}
		signaledReady = true
		readyCh <- startupResult{format: format, err: err}
	}

	var lastErr error
	for attempt := 0; attempt <= maxStreamReconnects; attempt++ {
		if s.ctx.Err() != nil {
			break
		}
		if attempt > 0 {
			backoff := time.Duration(attempt) * 500 * time.Millisecond
			if backoff > 3*time.Second {
				backoff = 3 * time.Second
			}
			select {
			case <-s.ctx.Done():
				return
			case <-time.After(backoff):
			}
		}

		producedFrames, format, err := s.streamOnce(isHLS, hasFFmpeg, func(f beep.Format) {
			signalReady(f, nil)
		})
		if s.ctx.Err() != nil {
			return
		}
		if !signaledReady && err != nil {
			// Do not silently retry unsupported codec/HTTP 4xx startup failures.
			if isFatalStartupErr(err) || attempt >= 1 {
				signalReady(beep.Format{}, err)
				s.ring.markFinished(err)
				return
			}
		}
		if err == nil && producedFrames == 0 {
			lastErr = io.EOF
			break
		}
		lastErr = err
		_ = format
		// Only auto-reconnect if we already streamed audio and hit a transient drop.
		if !signaledReady {
			continue
		}
		if err == nil {
			break
		}
	}

	if !signaledReady {
		if lastErr == nil {
			lastErr = fmt.Errorf("radio stream ended before audio arrived")
		}
		signalReady(beep.Format{}, lastErr)
	}
	s.ring.markFinished(lastErr)
}

type fatalStartupError struct {
	err error
}

func (e *fatalStartupError) Error() string { return e.err.Error() }
func (e *fatalStartupError) Unwrap() error { return e.err }

func isFatalStartupErr(err error) bool {
	var fe *fatalStartupError
	return errors.As(err, &fe)
}

func (s *liveRadioStreamer) streamOnce(
	isHLS bool,
	hasFFmpeg bool,
	onFirstFrame func(beep.Format),
) (int, beep.Format, error) {
	if isHLS {
		if !hasFFmpeg {
			return 0, beep.Format{}, &fatalStartupError{err: fmt.Errorf("ffmpeg is required for HLS radio streams")}
		}
		return s.streamViaFFmpegDirect(onFirstFrame)
	}

	req, err := http.NewRequestWithContext(s.ctx, http.MethodGet, s.streamURL, nil)
	if err != nil {
		return 0, beep.Format{}, &fatalStartupError{err: err}
	}
	req.Header.Set("User-Agent", defaultUserAgent)
	req.Header.Set("Icy-MetaData", "1")
	req.Header.Set("Accept", "*/*")

	// Use a dedicated shallow client without total request timeout so live streams can run indefinitely.
	streamHTTP := &http.Client{
		Transport:     s.httpClient.Transport,
		CheckRedirect: s.httpClient.CheckRedirect,
	}
	resp, err := streamHTTP.Do(req)
	if err != nil {
		if s.ctx.Err() != nil {
			return 0, beep.Format{}, s.ctx.Err()
		}
		// Legacy Shoutcast v1 sends "ICY 200 OK" which net/http rejects as malformed HTTP; ffmpeg handles it.
		if hasFFmpeg && isLegacyICYTransportErr(err) {
			return s.streamViaFFmpegDirect(onFirstFrame)
		}
		return 0, beep.Format{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 400 {
		err = fmt.Errorf("radio stream returned HTTP %d", resp.StatusCode)
		if resp.StatusCode < 500 {
			return 0, beep.Format{}, &fatalStartupError{err: err}
		}
		return 0, beep.Format{}, err
	}

	var body io.ReadCloser = resp.Body
	if metaintStr := strings.TrimSpace(resp.Header.Get("Icy-Metaint")); metaintStr != "" {
		if metaint, convErr := strconv.Atoi(metaintStr); convErr == nil && metaint > 0 {
			body = newICYReader(resp.Body, metaint, s.onTitle)
		}
	}

	if hasFFmpeg {
		return s.streamViaFFmpegPipe(body, onFirstFrame)
	}
	return s.streamViaBeepGo(body, resp.Header.Get("Content-Type"), s.streamURL, onFirstFrame)
}

func isLegacyICYTransportErr(err error) bool {
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "malformed http") || strings.Contains(msg, "icy")
}

func (s *liveRadioStreamer) streamViaFFmpegDirect(onFirstFrame func(beep.Format)) (int, beep.Format, error) {
	args := []string{
		"-v", "error",
		"-user_agent", defaultUserAgent,
		"-reconnect", "1",
		"-reconnect_streamed", "1",
		"-reconnect_delay_max", "5",
		"-i", s.streamURL,
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-ar", strconv.Itoa(radioSampleRate),
		"-ac", "2",
		"pipe:1",
	}
	cmd := exec.CommandContext(s.ctx, s.ffmpegPath, args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return 0, beep.Format{}, err
	}
	if err := cmd.Start(); err != nil {
		_ = stdout.Close()
		return 0, beep.Format{}, err
	}

	frames, pumpErr := s.pumpFFmpegPCM(stdout, onFirstFrame)
	_ = stdout.Close()
	waitErr := cmd.Wait()
	if pumpErr != nil {
		return frames, defaultRadioFormat(), pumpErr
	}
	return frames, defaultRadioFormat(), waitErr
}

func (s *liveRadioStreamer) streamViaFFmpegPipe(body io.ReadCloser, onFirstFrame func(beep.Format)) (int, beep.Format, error) {
	args := []string{
		"-v", "error",
		"-fflags", "+nobuffer",
		"-probesize", "8192",
		"-analyzeduration", "500000",
		"-i", "pipe:0",
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-ar", strconv.Itoa(radioSampleRate),
		"-ac", "2",
		"pipe:1",
	}
	cmd := exec.CommandContext(s.ctx, s.ffmpegPath, args...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return 0, beep.Format{}, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		_ = stdin.Close()
		return 0, beep.Format{}, err
	}
	if err := cmd.Start(); err != nil {
		_ = stdin.Close()
		_ = stdout.Close()
		return 0, beep.Format{}, err
	}

	copyDone := make(chan struct{})
	go func() {
		defer close(copyDone)
		defer stdin.Close()
		// Close body if context cancels so io.Copy unblocks promptly.
		stopWatch := context.AfterFunc(s.ctx, func() {
			_ = body.Close()
		})
		defer stopWatch()
		_, _ = io.Copy(stdin, body)
	}()

	frames, pumpErr := s.pumpFFmpegPCM(stdout, onFirstFrame)
	_ = stdout.Close()
	_ = body.Close()
	<-copyDone
	waitErr := cmd.Wait()
	if pumpErr != nil {
		return frames, defaultRadioFormat(), pumpErr
	}
	if waitErr != nil && frames == 0 {
		return 0, defaultRadioFormat(), waitErr
	}
	return frames, defaultRadioFormat(), nil
}

func (s *liveRadioStreamer) pumpFFmpegPCM(stdout io.Reader, onFirstFrame func(beep.Format)) (int, error) {
	reader := bufio.NewReaderSize(stdout, 32*1024)
	pcmBytes := make([]byte, 4096) // 1024 stereo S16LE frames
	samples := make([][2]float64, 1024)
	format := defaultRadioFormat()
	totalFrames := 0
	reported := false

	for {
		n, err := io.ReadFull(reader, pcmBytes)
		frames := n / 4
		if frames > 0 {
			for i := 0; i < frames; i++ {
				off := i * 4
				left := int16(binary.LittleEndian.Uint16(pcmBytes[off : off+2]))
				right := int16(binary.LittleEndian.Uint16(pcmBytes[off+2 : off+4]))
				samples[i][0] = float64(left) / 32768.0
				samples[i][1] = float64(right) / 32768.0
			}
			if !reported {
				reported = true
				onFirstFrame(format)
			}
			if !s.ring.push(s.ctx, samples[:frames]) {
				return totalFrames, s.ctx.Err()
			}
			totalFrames += frames
		}
		if err != nil {
			if err == io.EOF || err == io.ErrUnexpectedEOF {
				return totalFrames, nil
			}
			return totalFrames, err
		}
	}
}

func (s *liveRadioStreamer) streamViaBeepGo(
	body io.ReadCloser,
	contentType string,
	streamURL string,
	onFirstFrame func(beep.Format),
) (int, beep.Format, error) {
	ct := strings.ToLower(contentType)
	ext := ""
	if u, err := url.Parse(streamURL); err == nil {
		ext = strings.ToLower(path.Ext(u.Path))
	}

	var (
		dec    beep.StreamSeekCloser
		format beep.Format
		err    error
	)

	switch {
	case strings.Contains(ct, "ogg") || strings.Contains(ct, "vorbis") || ext == ".ogg" || ext == ".oga":
		if strings.Contains(ct, "opus") || ext == ".opus" {
			return 0, beep.Format{}, &fatalStartupError{err: fmt.Errorf("ffmpeg is required for Opus radio streams")}
		}
		dec, format, err = vorbis.Decode(body)
	case strings.Contains(ct, "flac") || ext == ".flac":
		dec, format, err = flac.Decode(body)
	case strings.Contains(ct, "aac") || strings.Contains(ct, "mp4") || ext == ".aac" || ext == ".m4a":
		return 0, beep.Format{}, &fatalStartupError{err: fmt.Errorf("ffmpeg is required for AAC radio streams")}
	case strings.Contains(ct, "mpeg") || strings.Contains(ct, "mp3") || ext == ".mp3" || ct == "" || strings.Contains(ct, "octet-stream"):
		dec, format, err = mp3.Decode(body)
	default:
		return 0, beep.Format{}, &fatalStartupError{err: fmt.Errorf("unsupported radio stream content-type %q without ffmpeg", contentType)}
	}
	if err != nil {
		return 0, beep.Format{}, err
	}
	defer dec.Close()

	stopWatch := context.AfterFunc(s.ctx, func() {
		_ = body.Close()
	})
	defer stopWatch()

	buf := make([][2]float64, 1024)
	totalFrames := 0
	reported := false

	for {
		n, ok := dec.Stream(buf)
		if n > 0 {
			if !reported {
				reported = true
				onFirstFrame(format)
			}
			if !s.ring.push(s.ctx, buf[:n]) {
				return totalFrames, format, s.ctx.Err()
			}
			totalFrames += n
		}
		if !ok {
			return totalFrames, format, dec.Err()
		}
	}
}

func defaultRadioFormat() beep.Format {
	return beep.Format{
		SampleRate:  beep.SampleRate(radioSampleRate),
		NumChannels: 2,
		Precision:   2,
	}
}

func (s *liveRadioStreamer) Stream(samples [][2]float64) (int, bool) {
	if len(samples) == 0 {
		return 0, true
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return 0, false
	}
	s.mu.Unlock()

	n, eof, _ := s.ring.pop(samples)
	if n > 0 {
		s.mu.Lock()
		s.pos += n
		s.underrunFrom = time.Time{}
		s.mu.Unlock()
		if n < len(samples) {
			clear(samples[n:])
		}
		return len(samples), true
	}

	if eof {
		return 0, false
	}

	// Temporary network underrun: emit silence without blocking audio hardware locks.
	s.mu.Lock()
	if s.underrunFrom.IsZero() {
		s.underrunFrom = time.Now()
	} else if time.Since(s.underrunFrom) > streamStallTimeout {
		s.mu.Unlock()
		_ = s.Close()
		return 0, false
	}
	s.mu.Unlock()

	clear(samples)
	time.Sleep(2 * time.Millisecond)
	return len(samples), true
}

func (s *liveRadioStreamer) Err() error {
	s.ring.mu.Lock()
	defer s.ring.mu.Unlock()
	return s.ring.err
}

func (s *liveRadioStreamer) Len() int {
	return 0
}

func (s *liveRadioStreamer) Position() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.pos
}

func (s *liveRadioStreamer) Seek(_ int) error {
	return nil
}

func (s *liveRadioStreamer) Close() error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return nil
	}
	s.closed = true
	s.mu.Unlock()

	s.cancel()
	s.ring.close()
	return nil
}
