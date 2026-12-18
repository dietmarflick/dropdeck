//go:build windows

package cd

import (
	"encoding/binary"
	"errors"
	"fmt"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const (
	fsctlLockVolume          = 0x00090018
	fsctlUnlockVolume        = 0x0009001C
	fsctlDismountVolume      = 0x00090020
	ioctlStorageCheckVerify  = 0x002D4800
	ioctlStorageMediaRemoval = 0x002D4804
	ioctlStorageEjectMedia   = 0x002D4808
	ioctlCdromReadTOC        = 0x00024000
	ioctlCdromRawRead        = 0x0002403E

	rawReadModeCDDA = 2
	msfPregapOffset = 150
)

type winTrackData struct {
	Reserved    uint8
	ControlAdr  uint8
	TrackNumber uint8
	Reserved1   uint8
	Address     [4]uint8
}

type winCdromTOC struct {
	Length     [2]uint8
	FirstTrack uint8
	LastTrack  uint8
	TrackData  [100]winTrackData
}

type winRawReadInfo struct {
	DiskOffset  int64
	SectorCount uint32
	TrackMode   uint32
}

type windowsDrive struct {
	configured string
}

// NewSystemDrive creates an optical drive implementation for Windows.
func NewSystemDrive(device string) Drive {
	return &windowsDrive{configured: strings.TrimSpace(device)}
}

func (d *windowsDrive) DevicePath() string {
	if d.configured != "" && !strings.EqualFold(d.configured, "auto") {
		p := d.configured
		if len(p) == 2 && p[1] == ':' {
			return `\\.\` + p
		}
		if len(p) == 3 && p[1] == ':' && (p[2] == '\\' || p[2] == '/') {
			return `\\.\` + p[:2]
		}
		return p
	}

	mask, err := windows.GetLogicalDrives()
	if err != nil {
		return ""
	}
	for i := 0; i < 26; i++ {
		if mask&(1<<uint(i)) == 0 {
			continue
		}
		letter := string(rune('A' + i))
		root, err := windows.UTF16PtrFromString(letter + `:\`)
		if err != nil {
			continue
		}
		if windows.GetDriveType(root) == windows.DRIVE_CDROM {
			return `\\.\` + letter + `:`
		}
	}
	return ""
}

func (d *windowsDrive) openHandle() (windows.Handle, error) {
	dev := d.DevicePath()
	if dev == "" {
		return windows.InvalidHandle, ErrNoDrive
	}
	p, err := windows.UTF16PtrFromString(dev)
	if err != nil {
		return windows.InvalidHandle, err
	}
	h, err := windows.CreateFile(
		p,
		windows.GENERIC_READ,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE,
		nil,
		windows.OPEN_EXISTING,
		windows.FILE_ATTRIBUTE_NORMAL,
		0,
	)
	if err != nil {
		return windows.InvalidHandle, err
	}
	return h, nil
}

func (d *windowsDrive) Status() (DriveStatus, error) {
	h, err := d.openHandle()
	if err != nil {
		if errors.Is(err, ErrNoDrive) || errors.Is(err, windows.ERROR_FILE_NOT_FOUND) || errors.Is(err, windows.ERROR_PATH_NOT_FOUND) {
			return DriveStatusNoDrive, nil
		}
		return DriveStatusNoDrive, err
	}
	defer windows.CloseHandle(h)

	var bytesReturned uint32
	err = windows.DeviceIoControl(h, ioctlStorageCheckVerify, nil, 0, nil, 0, &bytesReturned, nil)
	if err != nil {
		if errors.Is(err, windows.ERROR_NOT_READY) || errors.Is(err, windows.ERROR_MEDIA_CHANGED) || errors.Is(err, windows.ERROR_NO_MEDIA_IN_DRIVE) {
			return DriveStatusEmpty, nil
		}
		return DriveStatusNotReady, err
	}

	toc, err := readWinTOC(h)
	if err != nil {
		return DriveStatusNotReady, nil
	}
	if len(toc.AudioTracks()) == 0 {
		return DriveStatusDataDisc, nil
	}
	return DriveStatusAudioDisc, nil
}

func (d *windowsDrive) ReadTOC() (TOC, error) {
	h, err := d.openHandle()
	if err != nil {
		return TOC{}, err
	}
	defer windows.CloseHandle(h)
	return readWinTOC(h)
}

func readWinTOC(h windows.Handle) (TOC, error) {
	var toc winCdromTOC
	var bytesReturned uint32
	err := windows.DeviceIoControl(
		h,
		ioctlCdromReadTOC,
		nil,
		0,
		(*byte)(unsafe.Pointer(&toc)),
		uint32(unsafe.Sizeof(toc)),
		&bytesReturned,
		nil,
	)
	if err != nil {
		return TOC{}, fmt.Errorf("IOCTL_CDROM_READ_TOC: %w", err)
	}
	if toc.FirstTrack == 0 || toc.LastTrack < toc.FirstTrack {
		return TOC{}, ErrNoDisc
	}

	dataLen := int(binary.BigEndian.Uint16(toc.Length[:]))
	entryCount := (dataLen - 2) / 8
	if entryCount <= 0 || entryCount > len(toc.TrackData) {
		entryCount = int(toc.LastTrack-toc.FirstTrack) + 2
	}
	if entryCount > len(toc.TrackData) {
		entryCount = len(toc.TrackData)
	}

	msfToLBA := func(addr [4]uint8) int {
		m := int(addr[1])
		s := int(addr[2])
		f := int(addr[3])
		return (m*60+s)*SectorsPerSecond + f - msfPregapOffset
	}

	var leadoutLBA int
	hasLeadout := false
	type rawEntry struct {
		num     int
		lba     int
		isAudio bool
	}
	var raw []rawEntry
	for i := 0; i < entryCount; i++ {
		td := toc.TrackData[i]
		lba := msfToLBA(td.Address)
		if td.TrackNumber == 0xAA {
			leadoutLBA = lba
			hasLeadout = true
			continue
		}
		if int(td.TrackNumber) >= int(toc.FirstTrack) && int(td.TrackNumber) <= int(toc.LastTrack) {
			raw = append(raw, rawEntry{
				num:     int(td.TrackNumber),
				lba:     lba,
				isAudio: (td.ControlAdr & 0x04) == 0,
			})
		}
	}
	if !hasLeadout || len(raw) == 0 {
		return TOC{}, ErrNoDisc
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
		FirstTrack: int(toc.FirstTrack),
		LastTrack:  int(toc.LastTrack),
		LeadoutLBA: leadoutLBA,
		Tracks:     tracks,
	}, nil
}

func (d *windowsDrive) ReadSectors(startLBA int, count int, buf []byte) (int, error) {
	if count <= 0 {
		return 0, nil
	}
	if len(buf) < count*SectorSize {
		return 0, fmt.Errorf("buffer too small: need %d bytes, got %d", count*SectorSize, len(buf))
	}
	h, err := d.openHandle()
	if err != nil {
		return 0, err
	}
	defer windows.CloseHandle(h)

	const maxChunk = 26
	readTotal := 0
	for readTotal < count {
		chunk := count - readTotal
		if chunk > maxChunk {
			chunk = maxChunk
		}
		lba := startLBA + readTotal
		info := winRawReadInfo{
			DiskOffset:  int64(lba) * 2048,
			SectorCount: uint32(chunk),
			TrackMode:   rawReadModeCDDA,
		}
		outOffset := readTotal * SectorSize
		outSize := uint32(chunk * SectorSize)

		var lastErr error
		success := false
		for attempt := 0; attempt < 3; attempt++ {
			var bytesReturned uint32
			err := windows.DeviceIoControl(
				h,
				ioctlCdromRawRead,
				(*byte)(unsafe.Pointer(&info)),
				uint32(unsafe.Sizeof(info)),
				&buf[outOffset],
				outSize,
				&bytesReturned,
				nil,
			)
			if err == nil {
				success = true
				break
			}
			lastErr = err
		}
		if !success {
			return readTotal, fmt.Errorf("IOCTL_CDROM_RAW_READ(lba=%d, n=%d): %w", lba, chunk, lastErr)
		}
		readTotal += chunk
	}
	return readTotal, nil
}

func (d *windowsDrive) openHandleForEject() (windows.Handle, string, error) {
	dev := d.DevicePath()
	if dev == "" {
		return windows.InvalidHandle, "", ErrNoDrive
	}
	p, err := windows.UTF16PtrFromString(dev)
	if err != nil {
		return windows.InvalidHandle, dev, err
	}
	h, err := windows.CreateFile(
		p,
		windows.GENERIC_READ|windows.GENERIC_WRITE,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE,
		nil,
		windows.OPEN_EXISTING,
		windows.FILE_ATTRIBUTE_NORMAL,
		0,
	)
	if err != nil {
		h, err = windows.CreateFile(
			p,
			windows.GENERIC_READ,
			windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE,
			nil,
			windows.OPEN_EXISTING,
			windows.FILE_ATTRIBUTE_NORMAL,
			0,
		)
	}
	if err != nil {
		return windows.InvalidHandle, dev, err
	}
	return h, dev, nil
}

func waitUntilEjectedWin(h windows.Handle, timeout time.Duration) bool {
	deadline := time.Now().Add(timeout)
	for {
		var bytesReturned uint32
		err := windows.DeviceIoControl(h, ioctlStorageCheckVerify, nil, 0, nil, 0, &bytesReturned, nil)
		if err != nil {
			return true
		}
		if !time.Now().Before(deadline) {
			return false
		}
		time.Sleep(150 * time.Millisecond)
	}
}

func (d *windowsDrive) Eject() error {
	h, dev, err := d.openHandleForEject()
	if err != nil {
		return err
	}
	defer windows.CloseHandle(h)

	var bytesReturned uint32
	locked := false
	for i := 0; i < 3; i++ {
		if err := windows.DeviceIoControl(h, fsctlLockVolume, nil, 0, nil, 0, &bytesReturned, nil); err == nil {
			locked = true
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if locked {
		defer func() {
			var br uint32
			_ = windows.DeviceIoControl(h, fsctlUnlockVolume, nil, 0, nil, 0, &br, nil)
		}()
	}
	_ = windows.DeviceIoControl(h, fsctlDismountVolume, nil, 0, nil, 0, &bytesReturned, nil)

	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		prevent := byte(0)
		_ = windows.DeviceIoControl(h, ioctlStorageMediaRemoval, &prevent, 1, nil, 0, &bytesReturned, nil)

		if err := windows.DeviceIoControl(h, ioctlStorageEjectMedia, nil, 0, nil, 0, &bytesReturned, nil); err == nil {
			if waitUntilEjectedWin(h, 750*time.Millisecond) {
				return nil
			}
			lastErr = fmt.Errorf("IOCTL_STORAGE_EJECT_MEDIA succeeded but disc is still present")
		} else {
			lastErr = fmt.Errorf("IOCTL_STORAGE_EJECT_MEDIA: %w", err)
		}
		if attempt == 0 {
			time.Sleep(150 * time.Millisecond)
		}
	}

	return fmt.Errorf("failed to eject %s: %w", dev, lastErr)
}
