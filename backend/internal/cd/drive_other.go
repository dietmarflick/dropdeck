//go:build !linux && !windows

package cd

type noopDrive struct{}

// NewSystemDrive returns a graceful no-drive stub on unsupported operating systems.
func NewSystemDrive(_ string) Drive {
	return noopDrive{}
}

func (noopDrive) DevicePath() string { return "" }
func (noopDrive) Status() (DriveStatus, error) {
	return DriveStatusNoDrive, nil
}
func (noopDrive) ReadTOC() (TOC, error) {
	return TOC{}, ErrNoDrive
}
func (noopDrive) ReadSectors(_ int, _ int, _ []byte) (int, error) {
	return 0, ErrNoDrive
}
func (noopDrive) Eject() error {
	return ErrNoDrive
}
