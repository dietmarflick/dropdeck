package cd

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
)

type controllableDrive struct {
	mu           sync.Mutex
	device       string
	status       DriveStatus
	toc          TOC
	ejectErr     error
	onReadTOC    func()
	onEject      func()
	ejectCounter atomic.Int32
}

func (d *controllableDrive) DevicePath() string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.device
}

func (d *controllableDrive) Status() (DriveStatus, error) {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.status, nil
}

func (d *controllableDrive) ReadTOC() (TOC, error) {
	d.mu.Lock()
	cb := d.onReadTOC
	st := d.status
	toc := d.toc
	d.mu.Unlock()
	if cb != nil {
		cb()
	}
	if st != DriveStatusAudioDisc {
		return TOC{}, ErrNoDisc
	}
	return toc, nil
}

func (d *controllableDrive) ReadSectors(startLBA int, count int, buf []byte) (int, error) {
	return count, nil
}

func (d *controllableDrive) Eject() error {
	d.ejectCounter.Add(1)
	d.mu.Lock()
	cb := d.onEject
	err := d.ejectErr
	if err == nil {
		d.status = DriveStatusEmpty
	}
	d.mu.Unlock()
	if cb != nil {
		cb()
	}
	return err
}

func newEjectTestService(t *testing.T, drive Drive) (*Service, func()) {
	t.Helper()
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		store.Close()
		t.Fatalf("init library: %v", err)
	}
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	mbSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	meta := NewMetadataClientWithURLs(filepath.Join(dir, "cd_cache"), mbSrv.URL, mbSrv.URL, mbSrv.Client())
	cfg := config.Config{DataDir: dir, FFmpegPath: "ffmpeg"}
	svc := NewService(store, libSvc, pm, cfg, drive, meta)
	return svc, func() {
		svc.Close()
		mbSrv.Close()
		pm.Close()
		store.Close()
	}
}

func testTOC() TOC {
	return TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	}
}

func TestEjectFailurePreservesDiscState(t *testing.T) {
	drive := &controllableDrive{
		device:   "/dev/sr0",
		status:   DriveStatusAudioDisc,
		toc:      testTOC(),
		ejectErr: errors.New("tray locked"),
	}
	svc, cleanup := newEjectTestService(t, drive)
	defer cleanup()

	if st := svc.State(); !st.DiscPresent {
		t.Fatalf("expected initial DiscPresent=true, got %+v", st)
	}

	err := svc.Eject()
	if err == nil {
		t.Fatal("expected Eject() to return error when drive.Eject fails")
	}
	if st := svc.State(); !st.DiscPresent {
		t.Fatalf("expected DiscPresent to stay true after failed Eject, got %+v", st)
	}
}

func TestEjectPreventsStalePollOverwrite(t *testing.T) {
	inReadTOC := make(chan struct{})
	releaseReadTOC := make(chan struct{})
	var gateOnce sync.Once

	drive := &controllableDrive{
		device: "/dev/sr0",
		status: DriveStatusAudioDisc,
		toc:    testTOC(),
	}
	svc, cleanup := newEjectTestService(t, drive)
	defer cleanup()

	// Reset to empty first so the next PollNow() runs ReadTOC() and wants to transition DiscPresent -> true.
	drive.mu.Lock()
	drive.status = DriveStatusEmpty
	drive.mu.Unlock()
	svc.PollNow()
	if svc.State().DiscPresent {
		t.Fatal("expected DiscPresent=false after emptying drive")
	}

	drive.mu.Lock()
	drive.status = DriveStatusAudioDisc
	drive.onReadTOC = func() {
		gateOnce.Do(func() {
			close(inReadTOC)
			<-releaseReadTOC
		})
	}
	drive.mu.Unlock()

	pollDone := make(chan struct{})
	go func() {
		defer close(pollDone)
		svc.PollNow()
	}()

	<-inReadTOC

	ejectDone := make(chan error, 1)
	go func() {
		ejectDone <- svc.Eject()
	}()

	// Wait until Eject() has set ejecting=true & bumped ejectGen while waiting on driveMu.
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		svc.mu.Lock()
		ej := svc.ejecting
		svc.mu.Unlock()
		if ej {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}

	close(releaseReadTOC)
	<-pollDone
	if err := <-ejectDone; err != nil {
		t.Fatalf("Eject() failed: %v", err)
	}

	if st := svc.State(); st.DiscPresent {
		t.Fatalf("expected DiscPresent=false after Eject raced with PollNow, got %+v", st)
	}
}

func TestEjectWaitsForCancelledImport(t *testing.T) {
	drive := &controllableDrive{
		device: "/dev/sr0",
		status: DriveStatusAudioDisc,
		toc:    testTOC(),
	}
	svc, cleanup := newEjectTestService(t, drive)
	defer cleanup()

	ctx, cancel := context.WithCancel(context.Background())
	importDone := make(chan struct{})
	var importCleanedUp atomic.Bool

	svc.mu.Lock()
	svc.importCancel = cancel
	svc.importDone = importDone
	svc.state.ImportJob = &ImportJobState{Active: true, DiscID: svc.state.DiscID}
	svc.mu.Unlock()

	go func() {
		<-ctx.Done()
		time.Sleep(40 * time.Millisecond)
		importCleanedUp.Store(true)
		close(importDone)
	}()

	drive.mu.Lock()
	drive.onEject = func() {
		if !importCleanedUp.Load() {
			t.Errorf("drive.Eject() ran before cancelled import finished cleanup")
		}
	}
	drive.mu.Unlock()

	if err := svc.Eject(); err != nil {
		t.Fatalf("Eject() error: %v", err)
	}
	if !importCleanedUp.Load() {
		t.Fatal("expected import cleanup to complete before Eject returned")
	}
	if st := svc.State(); st.DiscPresent {
		t.Fatalf("expected DiscPresent=false after Eject, got %+v", st)
	}
}
