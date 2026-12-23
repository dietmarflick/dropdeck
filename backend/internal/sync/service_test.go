package sync_test

import (
	"bytes"
	"context"
	"encoding/binary"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
	"github.com/dropdeck/backend/internal/server"
	ddsync "github.com/dropdeck/backend/internal/sync"
	"github.com/dropdeck/backend/internal/ws"
)

type testInstance struct {
	store   *db.Store
	auth    *auth.Service
	lib     *library.Service
	pl      *playlist.Service
	pm      *player.Manager
	syncSvc *ddsync.Service
	httpSrv *httptest.Server
	token   string
}

func newTestInstance(t *testing.T, name string) *testInstance {
	t.Helper()
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, name+".db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	hub := ws.NewHub(pm)
	syncSvc := ddsync.NewService(store, libSvc, plSvc, pm)

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetSyncService(syncSvc)
	httpSrv := httptest.NewServer(srv.Handler())

	tok, _, err := authSvc.LoginOrRegister(context.Background(), "alice", "")
	if err != nil {
		t.Fatalf("login: %v", err)
	}

	t.Cleanup(func() {
		httpSrv.Close()
		syncSvc.Close()
		hub.Close()
		pm.Close()
		store.Close()
	})

	return &testInstance{
		store:   store,
		auth:    authSvc,
		lib:     libSvc,
		pl:      plSvc,
		pm:      pm,
		syncSvc: syncSvc,
		httpSrv: httpSrv,
		token:   tok,
	}
}

func makeWAV(samples int, seed byte) []byte {
	sampleRate := 8000
	dataSize := samples * 2
	buf := bytes.NewBuffer(make([]byte, 0, 44+dataSize))
	buf.WriteString("RIFF")
	_ = binary.Write(buf, binary.LittleEndian, uint32(36+dataSize))
	buf.WriteString("WAVEfmt ")
	_ = binary.Write(buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(buf, binary.LittleEndian, uint16(1))
	_ = binary.Write(buf, binary.LittleEndian, uint32(sampleRate))
	_ = binary.Write(buf, binary.LittleEndian, uint32(sampleRate*2))
	_ = binary.Write(buf, binary.LittleEndian, uint16(2))
	_ = binary.Write(buf, binary.LittleEndian, uint16(16))
	buf.WriteString("data")
	_ = binary.Write(buf, binary.LittleEndian, uint32(dataSize))
	for i := 0; i < dataSize; i++ {
		buf.WriteByte(seed ^ byte(i&0xff))
	}
	return buf.Bytes()
}

func waitForSyncDone(t *testing.T, inst *testInstance) ddsync.SyncJobState {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		st := inst.syncSvc.State(context.Background()).Job
		if st.Status == "completed" || st.Status == "failed" || st.Status == "cancelled" {
			return st
		}
		time.Sleep(25 * time.Millisecond)
	}
	t.Fatalf("timed out waiting for sync to finish")
	return ddsync.SyncJobState{}
}

func TestPullSyncAndTombstoneSoftDelete(t *testing.T) {
	ctx := context.Background()
	src := newTestInstance(t, "src")
	dst := newTestInstance(t, "dst")

	tr, created, err := src.lib.SaveUpload(ctx, bytes.NewReader(makeWAV(8000, 1)), "song1.wav", "alice")
	if err != nil || !created {
		t.Fatalf("upload src track: %v created=%v", err, created)
	}
	if _, err := src.pl.Create(ctx, "alice", "Road Trip", []string{tr.SHA256}); err != nil {
		t.Fatalf("create playlist: %v", err)
	}
	if err := src.store.SetTrackStar(ctx, "alice", tr.SHA256, true); err != nil {
		t.Fatalf("star track: %v", err)
	}

	// 1. Initial pull sync from src -> dst
	_, err = dst.syncSvc.StartPullSync("alice", ddsync.PullRequest{
		PeerID:       "src",
		SourceURL:    src.httpSrv.URL,
		SourceToken:  src.token,
		SourceName:   "Source",
		DeletionMode: db.DeletionModeHide,
	})
	if err != nil {
		t.Fatalf("start pull sync: %v", err)
	}
	job := waitForSyncDone(t, dst)
	if job.Status != "completed" || job.SyncedTracks != 1 {
		t.Fatalf("unexpected sync result: %+v", job)
	}

	if _, err := dst.store.GetTrack(ctx, tr.SHA256); err != nil {
		t.Fatalf("expected track on dst: %v", err)
	}
	pls, err := dst.pl.List(ctx, "alice", "")
	if err != nil || len(pls) != 1 || pls[0].Name != "Road Trip" {
		t.Fatalf("expected synced playlist on dst, got %+v err=%v", pls, err)
	}
	stars, err := dst.store.ListStarredTracks(ctx, "alice")
	if err != nil || len(stars) != 1 {
		t.Fatalf("expected synced star on dst, got %d err=%v", len(stars), err)
	}

	// 2. Hard delete on src -> soft-delete (hide) on dst
	time.Sleep(15 * time.Millisecond)
	if _, err := src.store.DeleteTracksBySHA256(ctx, []string{tr.SHA256}); err != nil {
		t.Fatalf("delete on src: %v", err)
	}
	_, err = dst.syncSvc.StartPullSync("alice", ddsync.PullRequest{
		PeerID:       "src",
		SourceURL:    src.httpSrv.URL,
		SourceToken:  src.token,
		SourceName:   "Source",
		DeletionMode: db.DeletionModeHide,
	})
	if err != nil {
		t.Fatalf("start second pull sync: %v", err)
	}
	job = waitForSyncDone(t, dst)
	if job.Status != "completed" || job.HiddenTracks != 1 {
		t.Fatalf("expected 1 hidden track on soft delete, got %+v", job)
	}
	if _, err := dst.store.GetTrack(ctx, tr.SHA256); err != nil {
		t.Fatalf("expected file to remain on dst under hide mode: %v", err)
	}

	// 3. Re-sync in reverse (dst -> src) should NOT re-import deleted track into src
	_, err = src.syncSvc.StartPullSync("alice", ddsync.PullRequest{
		PeerID:       "dst",
		SourceURL:    dst.httpSrv.URL,
		SourceToken:  dst.token,
		SourceName:   "Dest",
		DeletionMode: db.DeletionModeSkip,
	})
	if err != nil {
		t.Fatalf("start reverse pull sync: %v", err)
	}
	job = waitForSyncDone(t, src)
	if job.Status != "completed" || job.SyncedTracks != 0 {
		t.Fatalf("deleted track must not re-sync back, got %+v", job)
	}
	if _, err := src.store.GetTrack(ctx, tr.SHA256); err != db.ErrNotFound {
		t.Fatalf("expected track to stay deleted on src, got err=%v", err)
	}

	// 4. Verify /api/sync/clock works
	req, _ := http.NewRequest(http.MethodGet, dst.httpSrv.URL+"/api/sync/clock", nil)
	req.Header.Set("Authorization", "Bearer "+dst.token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("clock endpoint failed: %v status=%v", err, resp)
	}
	resp.Body.Close()
}

func TestMultiRoomNextAndHeartbeatSelfHeal(t *testing.T) {
	ctx := context.Background()
	leader := newTestInstance(t, "leader")
	follower := newTestInstance(t, "follower")

	tr1, _, err := leader.lib.SaveUpload(ctx, bytes.NewReader(makeWAV(8000, 1)), "one.wav", "alice")
	if err != nil {
		t.Fatalf("upload tr1: %v", err)
	}
	tr2, _, err := leader.lib.SaveUpload(ctx, bytes.NewReader(makeWAV(8000, 2)), "two.wav", "alice")
	if err != nil {
		t.Fatalf("upload tr2: %v", err)
	}
	if _, _, err := follower.lib.SaveUpload(ctx, bytes.NewReader(makeWAV(8000, 1)), "one.wav", "alice"); err != nil {
		t.Fatalf("follower upload tr1: %v", err)
	}
	if _, _, err := follower.lib.SaveUpload(ctx, bytes.NewReader(makeWAV(8000, 2)), "two.wav", "alice"); err != nil {
		t.Fatalf("follower upload tr2: %v", err)
	}

	if _, err := leader.store.UpsertSyncPeer(ctx, db.SyncPeer{
		ID:               "follower",
		Name:             "Follower",
		BaseURL:          follower.httpSrv.URL,
		AuthToken:        follower.token,
		LastStatus:       "completed",
		MultiRoomEnabled: true,
	}); err != nil {
		t.Fatalf("upsert peer: %v", err)
	}

	// Start queue on leader -> follower should start tr1 quickly (no 700ms sleep)
	if err := leader.pm.ReplaceQueueAndPlayAt([]db.Track{tr1, tr2}, 0); err != nil {
		t.Fatalf("leader replace queue: %v", err)
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		st := follower.pm.State()
		if st.Status == player.StatusPlaying && st.CurrentTrack != nil && st.CurrentTrack.SHA256 == tr1.SHA256 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st := follower.pm.State(); st.Status != player.StatusPlaying || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != tr1.SHA256 {
		t.Fatalf("expected follower playing tr1, got status=%s track=%+v", st.Status, st.CurrentTrack)
	}

	// Switch to next song on leader -> follower must switch to tr2
	if err := leader.pm.Next(); err != nil {
		t.Fatalf("leader next: %v", err)
	}
	deadline = time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		st := follower.pm.State()
		if st.Status == player.StatusPlaying && st.CurrentTrack != nil && st.CurrentTrack.SHA256 == tr2.SHA256 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if st := follower.pm.State(); st.Status != player.StatusPlaying || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != tr2.SHA256 {
		t.Fatalf("expected follower playing tr2 after Next(), got status=%s track=%+v", st.Status, st.CurrentTrack)
	}

	// Simulate follower falling out of sync onto tr1; heartbeat must self-heal back to tr2
	if err := follower.pm.LoadQueueAt([]db.Track{tr1, tr2}, 0, 0, true); err != nil {
		t.Fatalf("force follower back to tr1: %v", err)
	}
	if err := follower.syncSvc.ApplyRemoteCommand(ctx, ddsync.RemoteCommand{
		Action:       "heartbeat",
		TrackSHA256s: []string{tr1.SHA256, tr2.SHA256},
		StartIndex:   1,
		PositionMs:   500,
		LeaderTimeMs: time.Now().UnixMilli(),
		Status:       player.StatusPlaying,
	}); err != nil {
		t.Fatalf("heartbeat apply: %v", err)
	}
	if st := follower.pm.State(); st.CurrentTrack == nil || st.CurrentTrack.SHA256 != tr2.SHA256 {
		t.Fatalf("expected heartbeat self-heal to tr2, got %+v", st.CurrentTrack)
	}

	// Out-of-order stale heartbeat must NOT restart follower after a newer stop command.
	if err := follower.syncSvc.ApplyRemoteCommand(ctx, ddsync.RemoteCommand{
		Seq:    100,
		Action: "stop",
	}); err != nil {
		t.Fatalf("stop command: %v", err)
	}
	if err := follower.syncSvc.ApplyRemoteCommand(ctx, ddsync.RemoteCommand{
		Seq:          99,
		Action:       "heartbeat",
		TrackSHA256s: []string{tr1.SHA256, tr2.SHA256},
		StartIndex:   1,
		PositionMs:   1000,
		LeaderTimeMs: time.Now().UnixMilli(),
		Status:       player.StatusPlaying,
	}); err != nil {
		t.Fatalf("stale heartbeat apply: %v", err)
	}
	if st := follower.pm.State(); st.Status != player.StatusStopped {
		t.Fatalf("expected stale heartbeat to be ignored and follower to stay stopped, got %s", st.Status)
	}
}
