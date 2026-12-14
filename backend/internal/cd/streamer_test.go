package cd

import (
	"sync"
	"testing"
)

func TestCDDAStreamerStreamAndSeek(t *testing.T) {
	drive := NewMockDrive("/dev/mock0", TOC{
		FirstTrack: 1,
		LastTrack:  1,
		LeadoutLBA: 40,
		Tracks:     []TOCTrack{{Number: 1, StartLBA: 10, EndLBA: 40, IsAudio: true}},
	})
	var driveMu sync.Mutex
	streamer, format := NewCDDAStreamer(drive, &driveMu, 10, 40)
	defer streamer.Close()

	if format.SampleRate != 44100 || format.NumChannels != 2 {
		t.Fatalf("unexpected format: %+v", format)
	}
	wantLen := 30 * SamplesPerSector
	if streamer.Len() != wantLen {
		t.Fatalf("Len() = %d, want %d", streamer.Len(), wantLen)
	}

	samples := make([][2]float64, 100)
	n, ok := streamer.Stream(samples)
	if !ok || n != 100 {
		t.Fatalf("first Stream: n=%d ok=%v", n, ok)
	}
	if streamer.Position() != 100 {
		t.Fatalf("Position() = %d, want 100", streamer.Position())
	}

	// Verify sample 0 matches LBA 10, sample 0 -> (10*588 + 0) = 5880.
	gotSample0 := int16(samples[0][0] * 32768.0)
	if gotSample0 != 5880 {
		t.Fatalf("sample 0 = %d, want 5880", gotSample0)
	}

	// Seek across sector boundary to sample 5*588 + 25 (LBA 15, sample 25).
	target := 5*SamplesPerSector + 25
	if err := streamer.Seek(target); err != nil {
		t.Fatalf("Seek: %v", err)
	}
	if streamer.Position() != target {
		t.Fatalf("Position after seek = %d, want %d", streamer.Position(), target)
	}
	n, ok = streamer.Stream(samples[:10])
	if !ok || n != 10 {
		t.Fatalf("Stream after seek: n=%d ok=%v", n, ok)
	}
	wantSample := int16((15*SamplesPerSector + 25) % 30000)
	gotSeekSample := int16(samples[0][0] * 32768.0)
	if gotSeekSample != wantSample {
		t.Fatalf("sample at seek = %d, want %d", gotSeekSample, wantSample)
	}

	// Seek near end and drain cleanly.
	if err := streamer.Seek(wantLen - 5); err != nil {
		t.Fatalf("Seek near end: %v", err)
	}
	n, ok = streamer.Stream(samples[:10])
	if n != 5 || ok {
		t.Fatalf("expected (5, false) at EOF, got (%d, %v)", n, ok)
	}
}
