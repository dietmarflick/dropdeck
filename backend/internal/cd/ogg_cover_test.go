package cd

import (
	"bytes"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"

	"github.com/dhowden/tag"
)

func buildCommentPacket(magic string, vendor string, comments []string, framingBit bool) []byte {
	var buf bytes.Buffer
	buf.WriteString(magic)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(vendor)))
	buf.WriteString(vendor)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(comments)))
	for _, c := range comments {
		_ = binary.Write(&buf, binary.LittleEndian, uint32(len(c)))
		buf.WriteString(c)
	}
	if framingBit {
		buf.WriteByte(0x01)
	}
	return buf.Bytes()
}

func writeMinimalOgg(t *testing.T, path string, idHeader []byte, commentHeader []byte) {
	t.Helper()
	var out bytes.Buffer
	p0 := oggPage{
		headerType: 0x02, // BOS
		serial:     1234,
		seqNo:      0,
		segments:   []uint8{uint8(len(idHeader))},
		payload:    idHeader,
	}
	out.Write(encodeOggPage(p0))
	for _, p := range segmentPacketIntoPages(commentHeader, 1234, 1) {
		out.Write(encodeOggPage(p))
	}
	audioPayload := []byte{0x01, 0x02, 0x03, 0x04}
	out.Write(encodeOggPage(oggPage{
		headerType: 0x04, // EOS
		granulePos: 4410,
		serial:     1234,
		seqNo:      2,
		segments:   []uint8{uint8(len(audioPayload))},
		payload:    audioPayload,
	}))
	if err := os.WriteFile(path, out.Bytes(), 0o644); err != nil {
		t.Fatalf("write ogg: %v", err)
	}
}

func TestEmbedOggCoverOpusAndVorbisReadableByTag(t *testing.T) {
	pngBytes := makeTinyPNG(t)

	// 1. Ogg Opus stream
	opusHead := make([]byte, 19)
	copy(opusHead[:8], "OpusHead")
	opusHead[8] = 1
	opusHead[9] = 2
	opusTags := buildCommentPacket("OpusTags", "DropDeck", []string{
		"TITLE=CD Track",
		"ARTIST=CD Artist",
		"ALBUM=CD Album",
		"COMMENT=CD-Import",
	}, false)

	opusPath := filepath.Join(t.TempDir(), "track.opus")
	writeMinimalOgg(t, opusPath, opusHead, opusTags)

	if err := EmbedOggCover(opusPath, pngBytes, "image/png"); err != nil {
		t.Fatalf("EmbedOggCover opus: %v", err)
	}

	f, err := os.Open(opusPath)
	if err != nil {
		t.Fatalf("open opus: %v", err)
	}
	m, err := tag.ReadFrom(f)
	f.Close()
	if err != nil {
		t.Fatalf("tag.ReadFrom opus: %v", err)
	}
	if m.Title() != "CD Track" || m.Comment() != "CD-Import" {
		t.Fatalf("unexpected opus tags: title=%q comment=%q", m.Title(), m.Comment())
	}
	pic := m.Picture()
	if pic == nil || !bytes.Equal(pic.Data, pngBytes) {
		t.Fatalf("expected embedded opus cover art to match PNG bytes (pic=%v)", pic != nil)
	}

	// 2. Ogg Vorbis stream
	vorbisID := make([]byte, 30)
	vorbisID[0] = 0x01
	copy(vorbisID[1:7], "vorbis")
	vorbisComment := buildCommentPacket("\x03vorbis", "DropDeck", []string{
		"TITLE=Vorbis Track",
		"COMMENT=CD-Import",
	}, true)

	oggPath := filepath.Join(t.TempDir(), "track.ogg")
	writeMinimalOgg(t, oggPath, vorbisID, vorbisComment)

	if err := EmbedOggCover(oggPath, pngBytes, "image/png"); err != nil {
		t.Fatalf("EmbedOggCover vorbis: %v", err)
	}

	f2, err := os.Open(oggPath)
	if err != nil {
		t.Fatalf("open ogg: %v", err)
	}
	m2, err := tag.ReadFrom(f2)
	f2.Close()
	if err != nil {
		t.Fatalf("tag.ReadFrom ogg: %v", err)
	}
	if m2.Title() != "Vorbis Track" || m2.Comment() != "CD-Import" {
		t.Fatalf("unexpected vorbis tags: title=%q comment=%q", m2.Title(), m2.Comment())
	}
	pic2 := m2.Picture()
	if pic2 == nil || !bytes.Equal(pic2.Data, pngBytes) {
		t.Fatalf("expected embedded vorbis cover art to match PNG bytes")
	}
}
