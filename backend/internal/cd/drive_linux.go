//go:build linux

package cd

import (
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"runtime"
	"strings"
	"unsafe"

	"golang.org/x/sys/unix"
)

const (
	cdromReadTOCHdr   = 0x5305
	cdromReadTOCEntry = 0x5306
	cdromEject        = 0x5309
	cdromReadAudio    = 0x530e
	cdromDriveStatus  = 0x5326
	cdromDiscStatus   = 0x5327

	cdromLBA     = 0x01
	cdromLeadout = 0xAA

	cdslCurrent = uintptr(0x7fffffff)

	cdsNoInfo        = 0
	cdsNoDisc        = 1
	cdsTrayOpen      = 2
	cdsDriveNotReady = 3
	cdsDiscOK        = 4

	cdsAudio = 100
	cdsMixed = 105
)

type linuxTOCHdr struct {
	trk0 uint8
	trk1 uint8
}

type linuxTOCEntry struct {
	track    uint8
	adrCtrl  uint8
	format   uint8
	pad0     uint8
	addr     [4]byte
	datamode uint8
	pad1     [3]byte
}

type linuxReadAudio struct {
	addr       [4]byte
	addrFormat uint8
	pad0       [3]byte
	nframes    int32
	buf        *byte
}

func linuxTOCEntryIsAudio(adrCtrl uint8) bool {
	// On little-endian Linux (<uapi/linux/cdrom.h>), cdte_adr occupies bits 0..3
	// and cdte_ctrl occupies bits 4..7. Bit 0x04 in cdte_ctrl marks a data track.
	return ((adrCtrl >> 4) & 0x04) == 0
}

type linuxDrive struct {
	configured string
}

// NewSystemDrive creates an optical drive implementation for Linux.
func NewSystemDrive(device string) Drive {
	return &linuxDrive{configured: strings.TrimSpace(device)}
}

func (d *linuxDrive) DevicePath() string {
	if d.configured != "" && !strings.EqualFold(d.configured, "auto") {
		if _, err := os.Stat(d.configured); err == nil {
			return d.configured
		}
		return ""
	}
	candidates := []string{"/dev/cdrom", "/dev/sr0", "/dev/sr1", "/dev/sr2", "/dev/sr3"}
	for _, p := range candidates {
		if _, err := os.Stat(p); err == nil {
			return p
		}
	}
	return ""
}

func (d *linuxDrive) openFD() (int, string, error) {
	dev := d.DevicePath()
	if dev == "" {
		return -1, "", ErrNoDrive
	}
	fd, err := unix.Open(dev, unix.O_RDONLY|unix.O_NONBLOCK, 0)
	if err != nil {
		return -1, dev, err
	}
	return fd, dev, nil
}

func (d *linuxDrive) Status() (DriveStatus, error) {
	fd, _, err := d.openFD()
	if err != nil {
		if errors.Is(err, ErrNoDrive) || errors.Is(err, os.ErrNotExist) {
			return DriveStatusNoDrive, nil
		}
		return DriveStatusNoDrive, err
	}
	defer unix.Close(fd)

	drvStatus, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromDriveStatus, cdslCurrent)
	if errno != 0 {
		if errno == unix.ENOMEDIUM {
			return DriveStatusEmpty, nil
		}
		if errno == unix.ENOSYS || errno == unix.EINVAL {
			return statusFromTOC(fd)
		}
		return DriveStatusNotReady, errno
	}
	switch int(drvStatus) {
	case cdsNoInfo:
		return statusFromTOC(fd)
	case cdsNoDisc:
		return DriveStatusEmpty, nil
	case cdsTrayOpen:
		return DriveStatusTrayOpen, nil
	case cdsDriveNotReady:
		return DriveStatusNotReady, nil
	case cdsDiscOK:
		discStatus, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromDiscStatus, 0)
		if errno != 0 {
			if errno == unix.ENOSYS || errno == unix.EINVAL {
				return statusFromTOC(fd)
			}
			return DriveStatusNotReady, errno
		}
		if int(discStatus) == cdsNoInfo {
			return statusFromTOC(fd)
		}
		if int(discStatus) == cdsAudio || int(discStatus) == cdsMixed {
			return DriveStatusAudioDisc, nil
		}
		return DriveStatusDataDisc, nil
	default:
		return DriveStatusEmpty, nil
	}
}

func statusFromTOC(fd int) (DriveStatus, error) {
	toc, err := readTOCFromFD(fd)
	if err != nil {
		if errors.Is(err, unix.ENOMEDIUM) || errors.Is(err, unix.EIO) || errors.Is(err, ErrNoDisc) {
			return DriveStatusEmpty, nil
		}
		return DriveStatusNotReady, err
	}
	if len(toc.AudioTracks()) > 0 {
		return DriveStatusAudioDisc, nil
	}
	return DriveStatusDataDisc, nil
}

func (d *linuxDrive) ReadTOC() (TOC, error) {
	fd, _, err := d.openFD()
	if err != nil {
		return TOC{}, err
	}
	defer unix.Close(fd)
	return readTOCFromFD(fd)
}

func readTOCFromFD(fd int) (TOC, error) {
	var hdr linuxTOCHdr
	if _, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromReadTOCHdr, uintptr(unsafe.Pointer(&hdr))); errno != 0 {
		return TOC{}, fmt.Errorf("CDROMREADTOCHDR: %w", errno)
	}
	if hdr.trk0 == 0 || hdr.trk1 < hdr.trk0 {
		return TOC{}, ErrNoDisc
	}

	readEntry := func(track uint8) (lba int, isAudio bool, err error) {
		entry := linuxTOCEntry{
			track:  track,
			format: cdromLBA,
		}
		if _, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromReadTOCEntry, uintptr(unsafe.Pointer(&entry))); errno != 0 {
			return 0, false, fmt.Errorf("CDROMREADTOCENTRY(%d): %w", track, errno)
		}
		lbaVal := int(int32(binary.LittleEndian.Uint32(entry.addr[:])))
		return lbaVal, linuxTOCEntryIsAudio(entry.adrCtrl), nil
	}

	leadoutLBA, _, err := readEntry(cdromLeadout)
	if err != nil {
		return TOC{}, err
	}

	type rawEntry struct {
		num     int
		lba     int
		isAudio bool
	}
	raw := make([]rawEntry, 0, int(hdr.trk1-hdr.trk0+1))
	for trk := int(hdr.trk0); trk <= int(hdr.trk1); trk++ {
		lba, audio, err := readEntry(uint8(trk))
		if err != nil {
			return TOC{}, err
		}
		raw = append(raw, rawEntry{num: trk, lba: lba, isAudio: audio})
	}

	tracks := make([]TOCTrack, len(raw))
	for i, r := range raw {
		endLBA := leadoutLBA
		if i+1 < len(raw) {
			endLBA = raw[i+1].lba
		}
		tracks[i] = TOCTrack{
			Number:   r.num,
			StartLBA: r.lba,
			EndLBA:   endLBA,
			IsAudio:  r.isAudio,
		}
	}

	return TOC{
		FirstTrack: int(hdr.trk0),
		LastTrack:  int(hdr.trk1),
		LeadoutLBA: leadoutLBA,
		Tracks:     tracks,
	}, nil
}

func (d *linuxDrive) ReadSectors(startLBA int, count int, buf []byte) (int, error) {
	if count <= 0 {
		return 0, nil
	}
	if len(buf) < count*SectorSize {
		return 0, fmt.Errorf("buffer too small: need %d bytes, got %d", count*SectorSize, len(buf))
	}
	fd, _, err := d.openFD()
	if err != nil {
		return 0, err
	}
	defer unix.Close(fd)

	const maxChunk = 26
	readTotal := 0
	for readTotal < count {
		chunk := count - readTotal
		if chunk > maxChunk {
			chunk = maxChunk
		}
		lba := startLBA + readTotal
		var ra linuxReadAudio
		binary.LittleEndian.PutUint32(ra.addr[:], uint32(int32(lba)))
		ra.addrFormat = cdromLBA
		ra.nframes = int32(chunk)
		ra.buf = &buf[readTotal*SectorSize]

		var lastErrno unix.Errno
		success := false
		for attempt := 0; attempt < 3; attempt++ {
			_, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromReadAudio, uintptr(unsafe.Pointer(&ra)))
			if errno == 0 {
				success = true
				break
			}
			lastErrno = errno
		}
		runtime.KeepAlive(buf)
		if !success {
			return readTotal, fmt.Errorf("CDROMREADAUDIO(lba=%d, n=%d): %w", lba, chunk, lastErrno)
		}
		readTotal += chunk
	}
	return readTotal, nil
}

func (d *linuxDrive) Eject() error {
	fd, _, err := d.openFD()
	if err != nil {
		return err
	}
	defer unix.Close(fd)

	if _, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromEject, 0); errno != 0 {
		return fmt.Errorf("CDROMEJECT: %w", errno)
	}
	return nil
}
