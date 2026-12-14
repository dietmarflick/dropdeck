package player

import (
	"os/exec"
	"path/filepath"
	"testing"
)

func TestOpenAudioStreamOpusDecodeAndSeek(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg not installed on host; skipping Opus decode test")
	}

	opusPath := filepath.Join(t.TempDir(), "test.opus")
	cmd := exec.Command(
		"ffmpeg", "-y", "-v", "error",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=1",
		"-c:a", "libopus", "-b:a", "128k",
		opusPath,
	)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("generate test opus: %v (%s)", err, string(out))
	}

	SetFFmpegPath("ffmpeg")
	streamer, format, file, err := openAudioStream(opusPath)
	if err != nil {
		t.Fatalf("openAudioStream(.opus): %v", err)
	}
	if file != nil {
		file.Close()
		t.Fatalf("expected nil *os.File for ffmpeg stream")
	}
	defer streamer.Close()

	if format.SampleRate != 44100 || format.NumChannels != 2 {
		t.Fatalf("unexpected format: %+v", format)
	}
	if streamer.Len() <= 0 {
		t.Fatalf("expected positive Len(), got %d", streamer.Len())
	}

	buf := make([][2]float64, 512)
	n, ok := streamer.Stream(buf)
	if !ok || n != 512 {
		t.Fatalf("initial Stream: n=%d ok=%v err=%v", n, ok, streamer.Err())
	}

	mid := streamer.Len() / 2
	if err := streamer.Seek(mid); err != nil {
		t.Fatalf("Seek(%d): %v", mid, err)
	}
	if streamer.Position() != mid {
		t.Fatalf("Position after seek = %d, want %d", streamer.Position(), mid)
	}
	n, ok = streamer.Stream(buf)
	if n == 0 || streamer.Err() != nil {
		t.Fatalf("Stream after seek: n=%d ok=%v err=%v", n, ok, streamer.Err())
	}
}
