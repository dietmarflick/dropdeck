package cd

import (
	"encoding/binary"
	"sync"

	"github.com/gopxl/beep/v2"
)

const streamChunkSectors = 26

// CDDAStreamer streams raw 44.1kHz stereo S16LE sectors from an Audio CD track.
type CDDAStreamer struct {
	drive    Drive
	driveMu  *sync.Mutex
	startLBA int
	endLBA   int
	total    int

	mu         sync.Mutex
	pos        int
	buf        []byte
	bufStart   int // sample index corresponding to buf[0]
	bufSamples int
	closed     bool
	err        error
}

func NewCDDAStreamer(drive Drive, driveMu *sync.Mutex, startLBA, endLBA int) (*CDDAStreamer, beep.Format) {
	if endLBA < startLBA {
		endLBA = startLBA
	}
	totalSamples := (endLBA - startLBA) * SamplesPerSector
	format := beep.Format{
		SampleRate:  beep.SampleRate(CDDASampleRate),
		NumChannels: 2,
		Precision:   2,
	}
	return &CDDAStreamer{
		drive:    drive,
		driveMu:  driveMu,
		startLBA: startLBA,
		endLBA:   endLBA,
		total:    totalSamples,
		buf:      make([]byte, streamChunkSectors*SectorSize),
	}, format
}

func (s *CDDAStreamer) Stream(samples [][2]float64) (int, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if s.closed || s.pos >= s.total {
		return 0, false
	}

	filled := 0
	for filled < len(samples) && s.pos < s.total {
		if s.pos < s.bufStart || s.pos >= s.bufStart+s.bufSamples {
			if err := s.fillBufferLocked(); err != nil {
				s.err = err
				return filled, false
			}
			if s.bufSamples == 0 {
				return filled, false
			}
		}

		avail := (s.bufStart + s.bufSamples) - s.pos
		want := len(samples) - filled
		if want > avail {
			want = avail
		}
		bufOff := (s.pos - s.bufStart) * 4
		for i := 0; i < want; i++ {
			off := bufOff + i*4
			left := int16(binary.LittleEndian.Uint16(s.buf[off : off+2]))
			right := int16(binary.LittleEndian.Uint16(s.buf[off+2 : off+4]))
			samples[filled+i][0] = float64(left) / 32768.0
			samples[filled+i][1] = float64(right) / 32768.0
		}
		s.pos += want
		filled += want
	}

	return filled, s.pos < s.total
}

func (s *CDDAStreamer) fillBufferLocked() error {
	sectorOffset := s.pos / SamplesPerSector
	lba := s.startLBA + sectorOffset
	remainingSectors := s.endLBA - lba
	if remainingSectors <= 0 {
		s.bufSamples = 0
		return nil
	}
	toRead := streamChunkSectors
	if toRead > remainingSectors {
		toRead = remainingSectors
	}

	if s.driveMu != nil {
		s.driveMu.Lock()
	}
	readSectors, err := s.drive.ReadSectors(lba, toRead, s.buf)
	if s.driveMu != nil {
		s.driveMu.Unlock()
	}
	if readSectors <= 0 && err != nil {
		return err
	}
	s.bufStart = sectorOffset * SamplesPerSector
	s.bufSamples = readSectors * SamplesPerSector
	return nil
}

func (s *CDDAStreamer) Err() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.err
}

func (s *CDDAStreamer) Len() int {
	return s.total
}

func (s *CDDAStreamer) Position() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.pos
}

func (s *CDDAStreamer) Seek(p int) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p < 0 {
		p = 0
	}
	if p > s.total {
		p = s.total
	}
	s.pos = p
	return nil
}

func (s *CDDAStreamer) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closed = true
	return nil
}
