package cd

import (
	"encoding/binary"
	"sync"
)

// MockDrive is an in-memory Drive implementation for testing CD detection, playback, and import.
type MockDrive struct {
	mu      sync.Mutex
	device  string
	status  DriveStatus
	toc     TOC
	sectors map[int][]byte
	ejected bool
}

func NewMockDrive(device string, toc TOC) *MockDrive {
	return &MockDrive{
		device:  device,
		status:  DriveStatusAudioDisc,
		toc:     toc,
		sectors: make(map[int][]byte),
	}
}

func (m *MockDrive) SetStatus(st DriveStatus, toc TOC) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status = st
	m.toc = toc
}

func (m *MockDrive) DevicePath() string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.device
}

func (m *MockDrive) Status() (DriveStatus, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.status, nil
}

func (m *MockDrive) ReadTOC() (TOC, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.status != DriveStatusAudioDisc {
		return TOC{}, ErrNoDisc
	}
	return m.toc, nil
}

func (m *MockDrive) ReadSectors(startLBA int, count int, buf []byte) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for s := 0; s < count; s++ {
		lba := startLBA + s
		off := s * SectorSize
		if custom, ok := m.sectors[lba]; ok {
			copy(buf[off:off+SectorSize], custom)
			continue
		}
		for smp := 0; smp < SamplesPerSector; smp++ {
			sampleVal := int16((lba*SamplesPerSector + smp) % 30000)
			pos := off + smp*4
			binary.LittleEndian.PutUint16(buf[pos:pos+2], uint16(sampleVal))
			binary.LittleEndian.PutUint16(buf[pos+2:pos+4], uint16(-sampleVal))
		}
	}
	return count, nil
}

func (m *MockDrive) Eject() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.ejected = true
	m.status = DriveStatusEmpty
	return nil
}
