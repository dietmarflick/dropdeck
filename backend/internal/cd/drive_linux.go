//go:build linux

package cd

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/unix"
)

const (
	cdromReadTOCHdr   = 0x5305
	cdromReadTOCEntry = 0x5306
	cdromEject        = 0x5309
	cdromReadAudio    = 0x530e
	cdromClearOptions = 0x5321
	cdromDriveStatus  = 0x5326
	cdromDiscStatus   = 0x5327
	cdromLockDoor     = 0x5329

	cdoAutoClose = 0x01
	cdoLock      = 0x04

	sgIO          = 0x2285
	sgDxferNone   = -1
	sgInterfaceID = 'S'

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

type sgIOHdr struct {
	interfaceID    int32
	dxferDirection int32
	cmdLen         uint8
	mxSbLen        uint8
	iovecCount     uint16
	dxferLen       uint32
	dxferp         uintptr
	cmdp           *byte
	sbp            *byte
	timeout        uint32
	flags          uint32
	packID         int32
	usrPtr         uintptr
	status         uint8
	maskedStatus   uint8
	msgStatus      uint8
	sbLenWr        uint8
	hostStatus     uint16
	driverStatus   uint16
	resid          int32
	duration       uint32
	info           uint32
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

func driveStatusFD(fd int) (int, unix.Errno) {
	drvStatus, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromDriveStatus, cdslCurrent)
	return int(drvStatus), errno
}

func waitUntilEjectedFD(fd int, timeout time.Duration) (ejected bool, supported bool) {
	deadline := time.Now().Add(timeout)
	for {
		drvStatus, errno := driveStatusFD(fd)
		if errno != 0 {
			if errno == unix.ENOMEDIUM {
				return true, true
			}
			if errno == unix.ENOSYS || errno == unix.EINVAL {
				return false, false
			}
			return false, false
		}
		switch drvStatus {
		case cdsTrayOpen, cdsNoDisc, cdsDriveNotReady:
			return true, true
		case cdsNoInfo:
			return false, false
		case cdsDiscOK:
			if !time.Now().Before(deadline) {
				return false, true
			}
			time.Sleep(150 * time.Millisecond)
		default:
			return true, true
		}
	}
}

func sendSCSICmd(fd int, cdb []byte) error {
	sense := make([]byte, 32)
	hdr := sgIOHdr{
		interfaceID:    sgInterfaceID,
		dxferDirection: sgDxferNone,
		cmdLen:         uint8(len(cdb)),
		mxSbLen:        uint8(len(sense)),
		cmdp:           &cdb[0],
		sbp:            &sense[0],
		timeout:        10000,
	}
	_, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), sgIO, uintptr(unsafe.Pointer(&hdr)))
	runtime.KeepAlive(cdb)
	runtime.KeepAlive(sense)
	if errno != 0 {
		return errno
	}
	if hdr.status != 0 || hdr.hostStatus != 0 || hdr.driverStatus != 0 {
		return fmt.Errorf("scsi status=0x%02x host=0x%04x driver=0x%04x", hdr.status, hdr.hostStatus, hdr.driverStatus)
	}
	return nil
}

func ejectSCSI(fd int) error {
	// Best-effort unlock medium removal & wake standby drive before sending LoEj.
	_ = sendSCSICmd(fd, []byte{0x1e, 0, 0, 0, 0, 0})
	_ = sendSCSICmd(fd, []byte{0x1b, 0, 0, 0, 1, 0})
	return sendSCSICmd(fd, []byte{0x1b, 0, 0, 0, 2, 0})
}

func (d *linuxDrive) Eject() error {
	fd, dev, err := d.openFD()
	if err != nil {
		return err
	}

	// Best-effort door unlock and option clearing before attempting eject.
	_, _, _ = unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromClearOptions, cdoLock|cdoAutoClose)
	_, _, _ = unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromLockDoor, 0)

	var lastErr error

	// Attempt 1: standard CDROMEJECT ioctl.
	if _, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), cdromEject, 0); errno == 0 {
		ejected, supported := waitUntilEjectedFD(fd, 750*time.Millisecond)
		if ejected || !supported {
			_ = unix.Close(fd)
			return nil
		}
		lastErr = fmt.Errorf("CDROMEJECT succeeded but disc is still present")
	} else {
		lastErr = fmt.Errorf("CDROMEJECT: %w", errno)
	}

	// Attempt 2: SCSI SG_IO 3-step eject (unlock -> start/wake -> LoEj).
	if scsiErr := ejectSCSI(fd); scsiErr == nil {
		ejected, supported := waitUntilEjectedFD(fd, 750*time.Millisecond)
		if ejected || !supported {
			_ = unix.Close(fd)
			return nil
		}
		lastErr = fmt.Errorf("SCSI eject succeeded but disc is still present")
	} else {
		lastErr = fmt.Errorf("SCSI eject: %w (after %v)", scsiErr, lastErr)
	}

	// Close the fd before invoking external eject so cdi->use_count drops to 0.
	_ = unix.Close(fd)

	// Attempt 3: system `eject` CLI fallback if installed.
	if ejectBin, err := exec.LookPath("eject"); err == nil {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = exec.CommandContext(ctx, ejectBin, "-i", "off", dev).Run()
		out, cmdErr := exec.CommandContext(ctx, ejectBin, dev).CombinedOutput()
		if cmdErr == nil {
			time.Sleep(250 * time.Millisecond)
			if st, stErr := d.Status(); stErr == nil && st != DriveStatusAudioDisc && st != DriveStatusDataDisc {
				return nil
			}
			lastErr = fmt.Errorf("eject command succeeded but disc is still present")
		} else {
			lastErr = fmt.Errorf("eject %s: %v (%s)", dev, cmdErr, strings.TrimSpace(string(out)))
		}
	}

	return fmt.Errorf("failed to eject %s: %w", dev, lastErr)
}
