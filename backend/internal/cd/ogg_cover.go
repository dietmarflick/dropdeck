package cd

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"os"
)

var oggCRCTable = func() [256]uint32 {
	var t [256]uint32
	for i := 0; i < 256; i++ {
		r := uint32(i) << 24
		for j := 0; j < 8; j++ {
			if r&0x80000000 != 0 {
				r = (r << 1) ^ 0x04c11db7
			} else {
				r <<= 1
			}
		}
		t[i] = r
	}
	return t
}()

func oggPageCRC(page []byte) uint32 {
	var crc uint32
	for i, b := range page {
		if i >= 22 && i < 26 {
			b = 0
		}
		crc = (crc << 8) ^ oggCRCTable[byte(crc>>24)^b]
	}
	return crc
}

type oggPage struct {
	version    uint8
	headerType uint8
	granulePos uint64
	serial     uint32
	seqNo      uint32
	segments   []uint8
	payload    []byte
}

func parseOggPages(raw []byte) ([]oggPage, error) {
	var pages []oggPage
	off := 0
	for off < len(raw) {
		if off+27 > len(raw) || string(raw[off:off+4]) != "OggS" {
			return nil, fmt.Errorf("invalid OggS header at offset %d", off)
		}
		numSeg := int(raw[off+26])
		hdrEnd := off + 27 + numSeg
		if hdrEnd > len(raw) {
			return nil, fmt.Errorf("truncated Ogg segment table at offset %d", off)
		}
		segments := make([]uint8, numSeg)
		copy(segments, raw[off+27:hdrEnd])
		payloadLen := 0
		for _, s := range segments {
			payloadLen += int(s)
		}
		if hdrEnd+payloadLen > len(raw) {
			return nil, fmt.Errorf("truncated Ogg payload at offset %d", off)
		}
		payload := make([]byte, payloadLen)
		copy(payload, raw[hdrEnd:hdrEnd+payloadLen])
		pages = append(pages, oggPage{
			version:    raw[off+4],
			headerType: raw[off+5],
			granulePos: binary.LittleEndian.Uint64(raw[off+6 : off+14]),
			serial:     binary.LittleEndian.Uint32(raw[off+14 : off+18]),
			seqNo:      binary.LittleEndian.Uint32(raw[off+18 : off+22]),
			segments:   segments,
			payload:    payload,
		})
		off = hdrEnd + payloadLen
	}
	return pages, nil
}

func encodeOggPage(p oggPage) []byte {
	hdrLen := 27 + len(p.segments)
	buf := make([]byte, hdrLen+len(p.payload))
	copy(buf[0:4], "OggS")
	buf[4] = p.version
	buf[5] = p.headerType
	binary.LittleEndian.PutUint64(buf[6:14], p.granulePos)
	binary.LittleEndian.PutUint32(buf[14:18], p.serial)
	binary.LittleEndian.PutUint32(buf[18:22], p.seqNo)
	// Bytes 22..25 left zero during CRC computation.
	buf[26] = uint8(len(p.segments))
	copy(buf[27:hdrLen], p.segments)
	copy(buf[hdrLen:], p.payload)
	crc := oggPageCRC(buf)
	binary.LittleEndian.PutUint32(buf[22:26], crc)
	return buf
}

func buildMetadataBlockPicture(imgData []byte, mimeType string) string {
	if mimeType == "" {
		mimeType = "image/jpeg"
	}
	var width, height uint32
	if cfg, _, err := image.DecodeConfig(bytes.NewReader(imgData)); err == nil {
		width = uint32(cfg.Width)
		height = uint32(cfg.Height)
	}

	var buf bytes.Buffer
	_ = binary.Write(&buf, binary.BigEndian, uint32(3)) // Front Cover
	_ = binary.Write(&buf, binary.BigEndian, uint32(len(mimeType)))
	buf.WriteString(mimeType)
	_ = binary.Write(&buf, binary.BigEndian, uint32(0)) // Description length
	_ = binary.Write(&buf, binary.BigEndian, width)
	_ = binary.Write(&buf, binary.BigEndian, height)
	_ = binary.Write(&buf, binary.BigEndian, uint32(24)) // Color depth
	_ = binary.Write(&buf, binary.BigEndian, uint32(0))  // Indexed colors
	_ = binary.Write(&buf, binary.BigEndian, uint32(len(imgData)))
	buf.Write(imgData)
	return "METADATA_BLOCK_PICTURE=" + base64.StdEncoding.EncodeToString(buf.Bytes())
}

// EmbedOggCover injects an RFC 7845 / Xiph METADATA_BLOCK_PICTURE tag into an Ogg Opus or Ogg Vorbis file.
func EmbedOggCover(filePath string, imgData []byte, mimeType string) error {
	if len(imgData) == 0 {
		return nil
	}
	raw, err := os.ReadFile(filePath)
	if err != nil {
		return err
	}
	pages, err := parseOggPages(raw)
	if err != nil {
		return err
	}
	if len(pages) < 2 {
		return fmt.Errorf("ogg stream too short to hold comment header")
	}

	// Page 0 is the identification header (OpusHead or \x01vorbis).
	// Collect all pages belonging to packet 1 (the comment header packet).
	var commentPacket bytes.Buffer
	commentEndPage := 1
	for i := 1; i < len(pages); i++ {
		commentPacket.Write(pages[i].payload)
		commentEndPage = i
		// Packet ends when the last lacing value in the page is < 255.
		segs := pages[i].segments
		if len(segs) > 0 && segs[len(segs)-1] < 255 {
			break
		}
	}

	updatedPacket, err := appendCommentToHeaderPacket(commentPacket.Bytes(), buildMetadataBlockPicture(imgData, mimeType))
	if err != nil {
		return err
	}

	newCommentPages := segmentPacketIntoPages(updatedPacket, pages[1].serial, 1)

	var out bytes.Buffer
	out.Write(encodeOggPage(pages[0]))
	seq := uint32(1)
	for _, p := range newCommentPages {
		p.seqNo = seq
		seq++
		out.Write(encodeOggPage(p))
	}
	for i := commentEndPage + 1; i < len(pages); i++ {
		p := pages[i]
		p.seqNo = seq
		seq++
		out.Write(encodeOggPage(p))
	}

	tmp := filePath + ".covertmp"
	if err := os.WriteFile(tmp, out.Bytes(), 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, filePath)
}

func appendCommentToHeaderPacket(pkt []byte, entry string) ([]byte, error) {
	var prefixLen int
	var hasFramingBit bool
	switch {
	case len(pkt) >= 8 && string(pkt[:8]) == "OpusTags":
		prefixLen = 8
	case len(pkt) >= 7 && pkt[0] == 0x03 && string(pkt[1:7]) == "vorbis":
		prefixLen = 7
		hasFramingBit = true
	default:
		return nil, fmt.Errorf("unsupported Ogg comment header magic")
	}

	pos := prefixLen
	if pos+4 > len(pkt) {
		return nil, fmt.Errorf("truncated vendor length")
	}
	vendorLen := int(binary.LittleEndian.Uint32(pkt[pos : pos+4]))
	pos += 4
	if pos+vendorLen+4 > len(pkt) {
		return nil, fmt.Errorf("truncated vendor string")
	}
	pos += vendorLen

	countOffset := pos
	commentCount := binary.LittleEndian.Uint32(pkt[countOffset : countOffset+4])
	pos += 4

	for i := uint32(0); i < commentCount; i++ {
		if pos+4 > len(pkt) {
			return nil, fmt.Errorf("truncated comment length")
		}
		cLen := int(binary.LittleEndian.Uint32(pkt[pos : pos+4]))
		pos += 4
		if pos+cLen > len(pkt) {
			return nil, fmt.Errorf("truncated comment entry")
		}
		pos += cLen
	}

	var out bytes.Buffer
	out.Write(pkt[:countOffset])
	_ = binary.Write(&out, binary.LittleEndian, commentCount+1)
	out.Write(pkt[countOffset+4 : pos])
	_ = binary.Write(&out, binary.LittleEndian, uint32(len(entry)))
	out.WriteString(entry)
	if hasFramingBit {
		out.WriteByte(0x01)
	} else if pos < len(pkt) {
		out.Write(pkt[pos:])
	}
	return out.Bytes(), nil
}

func segmentPacketIntoPages(pkt []byte, serial uint32, startSeq uint32) []oggPage {
	var segs []uint8
	rem := len(pkt)
	for rem >= 255 {
		segs = append(segs, 255)
		rem -= 255
	}
	segs = append(segs, uint8(rem))

	var pages []oggPage
	pktOff := 0
	segOff := 0
	seq := startSeq
	for segOff < len(segs) {
		endSeg := segOff + 255
		if endSeg > len(segs) {
			endSeg = len(segs)
		}
		pageSegs := segs[segOff:endSeg]
		chunkLen := 0
		for _, s := range pageSegs {
			chunkLen += int(s)
		}
		var headerType uint8
		if segOff > 0 {
			headerType |= 0x01 // continued packet
		}
		granule := uint64(0)
		if endSeg < len(segs) {
			granule = ^uint64(0) // -1 when packet continues onto next page
		}
		pages = append(pages, oggPage{
			version:    0,
			headerType: headerType,
			granulePos: granule,
			serial:     serial,
			seqNo:      seq,
			segments:   pageSegs,
			payload:    pkt[pktOff : pktOff+chunkLen],
		})
		pktOff += chunkLen
		segOff = endSeg
		seq++
	}
	return pages
}
