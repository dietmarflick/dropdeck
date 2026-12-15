package radio

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"sync"
	"testing"
	"time"
)

// makeSilentMP3Frames produces count valid 44.1kHz joint-stereo 128kbps MPEG1 Layer III frames.
func makeSilentMP3Frames(count int) []byte {
	const frameSize = 417
	frame := make([]byte, frameSize)
	frame[0] = 0xFF
	frame[1] = 0xFB // MPEG1, Layer III, no CRC
	frame[2] = 0x90 // 128 kbps, 44100 Hz
	frame[3] = 0x64 // Joint stereo
	var buf bytes.Buffer
	for i := 0; i < count; i++ {
		buf.Write(frame)
	}
	return buf.Bytes()
}

func TestOpenLiveStreamPureGoMP3AndICY(t *testing.T) {
	mp3Data := makeSilentMP3Frames(16)
	metaint := len(mp3Data) / 2
	var rawStream bytes.Buffer
	rawStream.Write(mp3Data[:metaint])
	meta := "StreamTitle='Test Artist - Live Track';"
	pad := ((len(meta) + 15) / 16) * 16
	rawStream.WriteByte(byte(pad / 16))
	rawStream.WriteString(meta)
	for i := len(meta); i < pad; i++ {
		rawStream.WriteByte(0)
	}
	rawStream.Write(mp3Data[metaint:])

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "audio/mpeg")
		w.Header().Set("Icy-Metaint", fmt.Sprintf("%d", metaint))
		_, _ = w.Write(rawStream.Bytes())
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
		// Keep connection open briefly like a live stream until client closes.
		<-r.Context().Done()
	}))
	defer ts.Close()

	var (
		mu    sync.Mutex
		title string
	)
	streamer, format, err := OpenLiveStream(
		context.Background(),
		ts.URL+"/stream.mp3",
		"nonexistent-ffmpeg-binary-for-pure-go-test",
		ts.Client(),
		func(tTitle string) {
			mu.Lock()
			title = tTitle
			mu.Unlock()
		},
	)
	if err != nil {
		t.Fatalf("OpenLiveStream pure-Go MP3: %v", err)
	}

	if format.SampleRate != 44100 {
		t.Fatalf("expected 44100 sample rate, got %d", format.SampleRate)
	}
	if streamer.Len() != 0 {
		t.Fatalf("expected Len()==0 for live radio, got %d", streamer.Len())
	}
	if err := streamer.Seek(500); err != nil {
		t.Fatalf("Seek should be no-op, got %v", err)
	}

	samples := make([][2]float64, 512)
	n, ok := streamer.Stream(samples)
	if !ok || n == 0 {
		t.Fatalf("expected samples from live stream, got n=%d ok=%v err=%v", n, ok, streamer.Err())
	}

	deadline := time.Now().Add(1 * time.Second)
	for time.Now().Before(deadline) {
		mu.Lock()
		gotTitle := title
		mu.Unlock()
		if gotTitle == "Test Artist - Live Track" {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	mu.Lock()
	gotTitle := title
	mu.Unlock()
	if gotTitle != "Test Artist - Live Track" {
		t.Fatalf("expected ICY StreamTitle callback, got %q", gotTitle)
	}

	// Close must return promptly even though HTTP server handler waits on r.Context().Done().
	closeDone := make(chan error, 1)
	go func() {
		closeDone <- streamer.Close()
	}()
	select {
	case err := <-closeDone:
		if err != nil {
			t.Fatalf("Close returned error: %v", err)
		}
	case <-time.After(1 * time.Second):
		t.Fatalf("Close deadlocked on stalled live stream")
	}

	if _, ok := streamer.Stream(samples); ok {
		t.Fatalf("expected Stream() to return false after Close()")
	}
}

func TestOpenLiveStreamFFmpegPipeIfAvailable(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg not installed on host; skipping ffmpeg radio pipe test")
	}

	mp3Bytes, err := exec.Command(
		"ffmpeg", "-v", "error",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=1",
		"-f", "mp3", "-b:a", "128k",
		"pipe:1",
	).Output()
	if err != nil {
		t.Fatalf("generate test mp3: %v", err)
	}

	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "audio/mpeg")
		_, _ = w.Write(mp3Bytes)
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
		<-r.Context().Done()
	}))
	defer ts.Close()

	streamer, format, err := OpenLiveStream(
		context.Background(),
		ts.URL+"/radio.mp3",
		"ffmpeg",
		ts.Client(),
		nil,
	)
	if err != nil {
		t.Fatalf("OpenLiveStream ffmpeg: %v", err)
	}
	defer streamer.Close()

	if format.SampleRate != 44100 || format.NumChannels != 2 {
		t.Fatalf("unexpected format: %+v", format)
	}

	samples := make([][2]float64, 512)
	n, ok := streamer.Stream(samples)
	if !ok || n != 512 {
		t.Fatalf("expected 512 samples, got n=%d ok=%v err=%v", n, ok, streamer.Err())
	}
}
