package cd

import (
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"strings"
)

// ComputeDiscID computes the 28-character MusicBrainz DiscID for an Audio CD TOC.
func ComputeDiscID(toc TOC) (string, error) {
	audio := toc.AudioTracks()
	if len(audio) == 0 {
		return "", ErrNoDisc
	}

	first := audio[0].Number
	last := audio[len(audio)-1].Number
	if first < 1 || last > 99 || last < first {
		return "", fmt.Errorf("invalid audio track range %d..%d", first, last)
	}

	offsets := make(map[int]int, len(audio))
	for _, tr := range audio {
		offsets[tr.Number] = tr.StartLBA + 150
	}

	leadoutOffset := toc.LeadoutLBA + 150
	// Mixed-mode Enhanced CDs have a data session after the last audio track;
	// MusicBrainz adjusts leadout by subtracting the 11400-sector multisession gap.
	for _, tr := range toc.Tracks {
		if !tr.IsAudio && tr.Number == last+1 {
			leadoutOffset = tr.StartLBA + 150 - 11400
			break
		}
	}

	var b strings.Builder
	b.Grow(2 + 2 + 8 + 99*8)
	fmt.Fprintf(&b, "%02X%02X%08X", first, last, leadoutOffset)
	for slot := 1; slot <= 99; slot++ {
		if off, ok := offsets[slot]; ok {
			fmt.Fprintf(&b, "%08X", off)
		} else {
			b.WriteString("00000000")
		}
	}

	sum := sha1.Sum([]byte(b.String()))
	encoded := base64.StdEncoding.EncodeToString(sum[:])
	replacer := strings.NewReplacer("+", ".", "/", "_", "=", "-")
	return replacer.Replace(encoded), nil
}
