package cd

import (
	"crypto/sha1"
	"encoding/base64"
	"strings"
	"testing"
)

func TestComputeDiscIDStandardAndMixedMode(t *testing.T) {
	toc := TOC{
		FirstTrack: 1,
		LastTrack:  3,
		LeadoutLBA: 45000,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 15000, IsAudio: true},
			{Number: 2, StartLBA: 15000, EndLBA: 30000, IsAudio: true},
			{Number: 3, StartLBA: 30000, EndLBA: 45000, IsAudio: true},
		},
	}

	got, err := ComputeDiscID(toc)
	if err != nil {
		t.Fatalf("ComputeDiscID: %v", err)
	}
	if len(got) != 28 {
		t.Fatalf("expected 28-char discID, got %d (%q)", len(got), got)
	}
	if strings.ContainsAny(got, "+/=") {
		t.Fatalf("expected MusicBrainz modified base64 without +/=, got %q", got)
	}

	// Verify exact hex + SHA1 formula independently.
	hexPayload := "0103" + "0000B05E" + // 45000+150 = 45150 = 0xB05E
		"00000096" + // 0+150 = 150 = 0x96
		"00003B2E" + // 15000+150 = 15150 = 0x3B2E
		"000075C6" + // 30000+150 = 30150 = 0x75C6
		strings.Repeat("00000000", 96)
	sum := sha1.Sum([]byte(hexPayload))
	want := strings.NewReplacer("+", ".", "/", "_", "=", "-").Replace(base64.StdEncoding.EncodeToString(sum[:]))
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}

	// Mixed-mode CD: trailing data track at LBA 45000 -> leadout adjusts by -11400.
	mixedTOC := TOC{
		FirstTrack: 1,
		LastTrack:  3,
		LeadoutLBA: 60000,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 15000, IsAudio: true},
			{Number: 2, StartLBA: 15000, EndLBA: 45000, IsAudio: true},
			{Number: 3, StartLBA: 45000, EndLBA: 60000, IsAudio: false},
		},
	}
	mixedID, err := ComputeDiscID(mixedTOC)
	if err != nil {
		t.Fatalf("ComputeDiscID mixed: %v", err)
	}
	// Leadout offset = 45000 + 150 - 11400 = 33750 = 0x83D6
	mixedPayload := "0102" + "000083D6" + "00000096" + "00003B2E" + strings.Repeat("00000000", 97)
	mixedSum := sha1.Sum([]byte(mixedPayload))
	wantMixed := strings.NewReplacer("+", ".", "/", "_", "=", "-").Replace(base64.StdEncoding.EncodeToString(mixedSum[:]))
	if mixedID != wantMixed {
		t.Fatalf("mixed discID got %q, want %q", mixedID, wantMixed)
	}
}

func TestComputeDiscIDErrorsWithoutAudioTracks(t *testing.T) {
	_, err := ComputeDiscID(TOC{
		FirstTrack: 1,
		LastTrack:  1,
		LeadoutLBA: 1000,
		Tracks:     []TOCTrack{{Number: 1, StartLBA: 0, EndLBA: 1000, IsAudio: false}},
	})
	if err == nil {
		t.Fatal("expected error for data-only disc")
	}
}
