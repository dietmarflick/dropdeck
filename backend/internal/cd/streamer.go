package cd

import (
	"encoding/binary"
	"sync"

	"github.com/gopxl/beep/v2"
)

const (
	streamChunkSectors = 26
	readAheadChunks    = 12 // 12 * 26 = 312 sectors (~4.16s buffered)
)

type pcmChunk struct {
	startSample int
	data        []byte
	samples     int
}

// CDDAStreamer streams raw 44.1kHz stereo S16LE sectors from an Audio CD track
// using a lazy-started asynchronous read-ahead buffer to prevent drive/ALSA dropouts.
type CDDAStreamer struct {
	drive        Drive
	driveMu      *sync.Mutex
	startLBA     int
	endLBA       int
	totalSectors int
	total        int

	mu         sync.Mutex
	cond       *sync.Cond
	chunks     []pcmChunk
	readSector int
	pos        int
	gen        uint64
	eof        bool
	err        error
	closed     bool
	started    bool
	readerDone chan struct{}
}

func NewCDDAStreamer(drive Drive, driveMu *sync.Mutex, startLBA, endLBA int) (*CDDAStreamer, beep.Format) {
	if endLBA < startLBA {
		endLBA = startLBA
	}
	totalSectors := endLBA - startLBA
	totalSamples := totalSectors * SamplesPerSector
	format := beep.Format{
		SampleRate:  beep.SampleRate(CDDASampleRate),
		NumChannels: 2,
		Precision:   2,
	}
	s := &CDDAStreamer{
		drive:        drive,
		driveMu:      driveMu,
		startLBA:     startLBA,
		endLBA:       endLBA,
		totalSectors: totalSectors,
		total:        totalSamples,
		eof:          totalSectors == 0,
	}
	s.cond = sync.NewCond(&s.mu)
	return s, format
}

func (s *CDDAStreamer) ensureStartedLocked() {
	if s.started || s.closed {
		return
	}
	s.started = true
	s.readerDone = make(chan struct{})
	go s.readLoop()
}

func (s *CDDAStreamer) readLoop() {
	defer close(s.readerDone)

	for {
		s.mu.Lock()
		for !s.closed && (len(s.chunks) >= readAheadChunks || s.eof || s.err != nil) {
			s.cond.Wait()
		}
		if s.closed {
			s.mu.Unlock()
			return
		}
		sectorOffset := s.readSector
		remaining := s.totalSectors - sectorOffset
		if remaining <= 0 {
			s.eof = true
			s.cond.Broadcast()
			s.mu.Unlock()
			continue
		}
		toRead := streamChunkSectors
		if toRead > remaining {
			toRead = remaining
		}
		gen := s.gen
		s.mu.Unlock()

		buf := make([]byte, toRead*SectorSize)
		if s.driveMu != nil {
			s.driveMu.Lock()
		}
		readSectors, err := s.drive.ReadSectors(s.startLBA+sectorOffset, toRead, buf)
		if s.driveMu != nil {
			s.driveMu.Unlock()
		}

		s.mu.Lock()
		if s.closed || s.gen != gen {
			s.mu.Unlock()
			continue
		}
		if readSectors > 0 {
			nBytes := readSectors * SectorSize
			s.chunks = append(s.chunks, pcmChunk{
				startSample: sectorOffset * SamplesPerSector,
				data:        buf[:nBytes],
				samples:     readSectors * SamplesPerSector,
			})
			s.readSector = sectorOffset + readSectors
			if s.readSector >= s.totalSectors {
				s.eof = true
			}
		} else if err == nil {
			s.eof = true
		}
		if err != nil {
			s.err = err
		}
		s.cond.Broadcast()
		s.mu.Unlock()
	}
}

func (s *CDDAStreamer) Stream(samples [][2]float64) (int, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if s.closed || s.pos >= s.total {
		return 0, false
	}
	s.ensureStartedLocked()

	filled := 0
	for filled < len(samples) && s.pos < s.total {
		for len(s.chunks) == 0 && !s.closed && !s.eof && s.err == nil {
			s.cond.Wait()
		}
		if s.closed || len(s.chunks) == 0 {
			return filled, false
		}

		head := &s.chunks[0]
		if s.pos >= head.startSample+head.samples {
			s.chunks = s.chunks[1:]
			s.cond.Broadcast()
			continue
		}

		offsetInChunk := s.pos - head.startSample
		avail := head.samples - offsetInChunk
		want := len(samples) - filled
		if want > avail {
			want = avail
		}
		bufOff := offsetInChunk * 4
		for i := 0; i < want; i++ {
			off := bufOff + i*4
			left := int16(binary.LittleEndian.Uint16(head.data[off : off+2]))
			right := int16(binary.LittleEndian.Uint16(head.data[off+2 : off+4]))
			samples[filled+i][0] = float64(left) / 32768.0
			samples[filled+i][1] = float64(right) / 32768.0
		}
		s.pos += want
		filled += want

		if s.pos >= head.startSample+head.samples {
			s.chunks = s.chunks[1:]
			s.cond.Broadcast()
		}
	}

	return filled, s.pos < s.total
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

	if len(s.chunks) > 0 {
		firstStart := s.chunks[0].startSample
		last := s.chunks[len(s.chunks)-1]
		lastEnd := last.startSample + last.samples
		if p >= firstStart && p < lastEnd {
			for len(s.chunks) > 0 && p >= s.chunks[0].startSample+s.chunks[0].samples {
				s.chunks = s.chunks[1:]
			}
			s.pos = p
			s.cond.Broadcast()
			return nil
		}
	}

	s.pos = p
	s.gen++
	s.chunks = nil
	s.readSector = p / SamplesPerSector
	s.eof = s.readSector >= s.totalSectors
	s.err = nil
	s.cond.Broadcast()
	return nil
}

func (s *CDDAStreamer) Close() error {
	s.mu.Lock()
	if s.closed {
		done := s.readerDone
		started := s.started
		s.mu.Unlock()
		if started && done != nil {
			<-done
		}
		return nil
	}
	s.closed = true
	done := s.readerDone
	started := s.started
	s.cond.Broadcast()
	s.mu.Unlock()

	if started && done != nil {
		<-done
	}
	return nil
}
