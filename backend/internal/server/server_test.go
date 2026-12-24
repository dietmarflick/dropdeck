package server_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/cd"
	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/lyrics"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
	"github.com/dropdeck/backend/internal/radio"
	"github.com/dropdeck/backend/internal/server"
	"github.com/dropdeck/backend/internal/ws"
)

func newTestServer(t *testing.T) (http.Handler, func()) {
	t.Helper()
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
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

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	cleanup := func() {
		hub.Close()
		pm.Close()
		store.Close()
	}
	return srv.Handler(), cleanup
}

// makeMinimalWAV creates a valid 0.1s 44100Hz stereo PCM WAV in memory.
func makeMinimalWAV() []byte {
	const numSamples = 4410
	const dataSize = numSamples * 4
	buf := new(bytes.Buffer)
	buf.WriteString("RIFF")
	_ = binary.Write(buf, binary.LittleEndian, uint32(36+dataSize))
	buf.WriteString("WAVEfmt ")
	_ = binary.Write(buf, binary.LittleEndian, uint32(16))
	_ = binary.Write(buf, binary.LittleEndian, uint16(1))     // PCM
	_ = binary.Write(buf, binary.LittleEndian, uint16(2))     // Stereo
	_ = binary.Write(buf, binary.LittleEndian, uint32(44100)) // SampleRate
	_ = binary.Write(buf, binary.LittleEndian, uint32(176400))
	_ = binary.Write(buf, binary.LittleEndian, uint16(4))
	_ = binary.Write(buf, binary.LittleEndian, uint16(16))
	buf.WriteString("data")
	_ = binary.Write(buf, binary.LittleEndian, uint32(dataSize))
	buf.Write(make([]byte, dataSize))
	return buf.Bytes()
}

func TestEndToEndUploadDedupSearchPlaylistAndPlay(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	// 1. Login user alice (passwordless)
	aliceTok := loginUser(t, handler, "alice", "")
	// 2. Login user bob (with password)
	bobTok := loginUser(t, handler, "bob", "secret123")

	wavBytes := makeMinimalWAV()
	sum := sha256.Sum256(wavBytes)
	sumHex := hex.EncodeToString(sum[:])

	// 3. Pre-upload check (miss)
	req := httptest.NewRequest(http.MethodPost, "/api/tracks/check", bytes.NewBufferString(`{"sha256":"`+sumHex+`"}`))
	req.Header.Set("Authorization", "Bearer "+aliceTok)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("check failed: %d %s", rec.Code, rec.Body.String())
	}

	// 4. Upload 1:1 as alice
	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wavBytes))
	upReq.Header.Set("Authorization", "Bearer "+aliceTok)
	upReq.Header.Set("X-Filename", "Chill_Beat.wav")
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d %s", upRec.Code, upRec.Body.String())
	}

	// 5. Bob checks same SHA-256 -> deduplicated & claimed
	bobCheck := httptest.NewRequest(http.MethodPost, "/api/tracks/check", bytes.NewBufferString(`{"sha256":"`+sumHex+`"}`))
	bobCheck.Header.Set("Authorization", "Bearer "+bobTok)
	bobRec := httptest.NewRecorder()
	handler.ServeHTTP(bobRec, bobCheck)
	if bobRec.Code != http.StatusOK {
		t.Fatalf("bob check failed: %d", bobRec.Code)
	}
	var checkResp struct {
		Exists bool     `json:"exists"`
		Track  db.Track `json:"track"`
	}
	_ = json.Unmarshal(bobRec.Body.Bytes(), &checkResp)
	if !checkResp.Exists || len(checkResp.Track.Uploaders) != 2 {
		t.Fatalf("expected 2 uploaders after dedup claim, got %+v", checkResp)
	}

	// 6. Search FTS5
	searchReq := httptest.NewRequest(http.MethodGet, "/api/search?q=Chill", nil)
	searchReq.Header.Set("Authorization", "Bearer "+aliceTok)
	searchRec := httptest.NewRecorder()
	handler.ServeHTTP(searchRec, searchReq)
	if searchRec.Code != http.StatusOK {
		t.Fatalf("search failed: %d", searchRec.Code)
	}
	var sr db.SearchResult
	_ = json.Unmarshal(searchRec.Body.Bytes(), &sr)
	if len(sr.Tracks) != 1 || sr.Tracks[0].SHA256 != sumHex {
		t.Fatalf("unexpected search result: %+v", sr)
	}

	// 7. Create & play playlist
	plReq := httptest.NewRequest(http.MethodPost, "/api/playlists", bytes.NewBufferString(`{"name":"Favorites","track_sha256s":["`+sumHex+`"]}`))
	plReq.Header.Set("Authorization", "Bearer "+aliceTok)
	plRec := httptest.NewRecorder()
	handler.ServeHTTP(plRec, plReq)
	if plRec.Code != http.StatusCreated {
		t.Fatalf("create playlist failed: %d %s", plRec.Code, plRec.Body.String())
	}
	var plResp struct {
		ID string `json:"id"`
	}
	_ = json.Unmarshal(plRec.Body.Bytes(), &plResp)

	playPlReq := httptest.NewRequest(http.MethodPost, "/api/playlists/"+plResp.ID+"/play", bytes.NewBufferString(`{"replace_queue":true}`))
	playPlReq.Header.Set("Authorization", "Bearer "+aliceTok)
	playPlRec := httptest.NewRecorder()
	handler.ServeHTTP(playPlRec, playPlReq)
	if playPlRec.Code != http.StatusOK {
		t.Fatalf("play playlist failed: %d %s", playPlRec.Code, playPlRec.Body.String())
	}
	var st player.State
	_ = json.Unmarshal(playPlRec.Body.Bytes(), &st)
	if st.Status != player.StatusPlaying || len(st.Queue) != 1 {
		t.Fatalf("unexpected player state: %+v", st)
	}
}

func loginUser(t *testing.T, handler http.Handler, username, password string) string {
	t.Helper()
	body, _ := json.Marshal(map[string]string{"username": username, "password": password})
	req := httptest.NewRequest(http.MethodPost, "/api/auth/login", bytes.NewReader(body))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("login %s failed: %d %s", username, rec.Code, rec.Body.String())
	}
	var resp struct {
		Token string `json:"token"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &resp)
	return resp.Token
}

func TestSessionPersistenceAndUnauthorizedContentType(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	auth1 := auth.NewService(store, filepath.Join(dir, "users"))
	tok, _, err := auth1.LoginOrRegister(context.Background(), "alice", "")
	if err != nil {
		t.Fatalf("login: %v", err)
	}

	// Simulate server restart with fresh auth.Service (empty in-memory token cache)
	auth2 := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, _ := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string { return "" })
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()
	handler := server.New(store, auth2, libSvc, plSvc, pm, hub, "noop").Handler()

	// Persisted token should still authenticate
	req := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected persisted token to work, got %d %s", rec.Code, rec.Body.String())
	}

	// Unauthenticated request should return application/json 401
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/player/state", nil)
	unauthRec := httptest.NewRecorder()
	handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401, got %d", unauthRec.Code)
	}
	if ct := unauthRec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		t.Fatalf("expected application/json Content-Type on 401, got %q", ct)
	}
}

func TestPlaylistPathTraversalRejectedAndDiskSync(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	_, _, err = authSvc.LoginOrRegister(context.Background(), "alice", "")
	if err != nil {
		t.Fatalf("login alice: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))

	// Path traversal attempt must fail with ErrNotFound
	if _, err := plSvc.Get(context.Background(), "alice", "../secret"); err != playlist.ErrNotFound {
		t.Fatalf("expected ErrNotFound for traversal id, got %v", err)
	}

	// Drop a playlist JSON directly on disk and verify SyncAllFromDisk indexes it
	plDir := filepath.Join(dir, "users", "alice", "playlists")
	raw := `{"id":"deadbeef12345678","username":"alice","name":"DiskSynced","track_sha256s":["abc"]}`
	if err := os.WriteFile(filepath.Join(plDir, "deadbeef12345678.json"), []byte(raw), 0o644); err != nil {
		t.Fatalf("write playlist json: %v", err)
	}
	if err := plSvc.SyncAllFromDisk(context.Background()); err != nil {
		t.Fatalf("SyncAllFromDisk: %v", err)
	}
	list, err := plSvc.List(context.Background(), "alice", "DiskSynced")
	if err != nil || len(list) != 1 || list[0].ID != "deadbeef12345678" || list[0].TrackCount != 1 {
		t.Fatalf("expected synced playlist in index, got %+v (err=%v)", list, err)
	}
}

func TestUnicodeSearchAndAlbumArtistFilter(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create user: %v", err)
	}

	// Two artists sharing the same album name + Unicode artist name
	_, err = store.InsertTrack(ctx, db.Track{
		SHA256: "111", Ext: ".flac", OriginalFilename: "a.flac",
		Title: "Hyperballad", Artist: "Björk", Album: "Greatest Hits", TrackNumber: 2, UploadedBy: "alice",
	})
	if err != nil {
		t.Fatalf("insert 1: %v", err)
	}
	_, err = store.InsertTrack(ctx, db.Track{
		SHA256: "222", Ext: ".flac", OriginalFilename: "b.flac",
		Title: "Army of Me", Artist: "Björk", Album: "Greatest Hits", TrackNumber: 1, UploadedBy: "alice",
	})
	if err != nil {
		t.Fatalf("insert 2: %v", err)
	}
	_, err = store.InsertTrack(ctx, db.Track{
		SHA256: "333", Ext: ".flac", OriginalFilename: "c.flac",
		Title: "Other Song", Artist: "Other Artist", Album: "Greatest Hits", TrackNumber: 1, UploadedBy: "alice",
	})
	if err != nil {
		t.Fatalf("insert 3: %v", err)
	}

	// Unicode search should match Björk and report accurate counts
	sr, err := store.Search(ctx, "alice", "Björk", "", "", "")
	if err != nil {
		t.Fatalf("search: %v", err)
	}
	if len(sr.Tracks) != 2 {
		t.Fatalf("expected 2 tracks for Björk, got %d", len(sr.Tracks))
	}
	if len(sr.Artists) != 1 || sr.Artists[0].TrackCount != 2 || sr.Artists[0].AlbumCount != 1 {
		t.Fatalf("expected artist counts 2 tracks / 1 album, got %+v", sr.Artists)
	}
	if len(sr.Albums) != 1 || sr.Albums[0].TrackCount != 2 || len(sr.Albums[0].Tracks) != 2 {
		t.Fatalf("expected album counts 2 tracks, got %+v", sr.Albums)
	}

	// ListAlbums filtered by artist must only include that artist's tracks, ordered by track_number
	albums, err := store.ListAlbums(ctx, "Björk")
	if err != nil {
		t.Fatalf("ListAlbums: %v", err)
	}
	if len(albums) != 1 || len(albums[0].Tracks) != 2 {
		t.Fatalf("expected 1 album with 2 Björk tracks, got %+v", albums)
	}
	if albums[0].Tracks[0].TrackNumber != 1 || albums[0].Tracks[1].TrackNumber != 2 {
		t.Fatalf("expected tracks sorted by track_number, got %+v", albums[0].Tracks)
	}
}

func TestPlayerModeGaplessAndQueueReplace(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	tok := loginUser(t, handler, "alice", "")

	// Enable gapless and optimize modes via API
	modeReq := httptest.NewRequest(http.MethodPost, "/api/player/mode", bytes.NewBufferString(`{"gapless":true,"optimize":true}`))
	modeReq.Header.Set("Authorization", "Bearer "+tok)
	modeRec := httptest.NewRecorder()
	handler.ServeHTTP(modeRec, modeReq)
	if modeRec.Code != http.StatusOK {
		t.Fatalf("mode failed: %d %s", modeRec.Code, modeRec.Body.String())
	}
	var st player.State
	if err := json.Unmarshal(modeRec.Body.Bytes(), &st); err != nil {
		t.Fatalf("unmarshal state: %v", err)
	}
	if !st.Gapless || !st.Optimize {
		t.Fatalf("expected gapless=true and optimize=true, got %+v", st)
	}

	// Upload two tracks and replace queue starting at index 1
	wav1 := makeMinimalWAV()
	wav2 := append(makeMinimalWAV(), 0x00, 0x00)
	up1 := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav1))
	up1.Header.Set("Authorization", "Bearer "+tok)
	up1.Header.Set("X-Filename", "track1.wav")
	rec1 := httptest.NewRecorder()
	handler.ServeHTTP(rec1, up1)
	if rec1.Code != http.StatusCreated {
		t.Fatalf("upload 1 failed: %d", rec1.Code)
	}
	var r1 struct{ Track db.Track `json:"track"` }
	_ = json.Unmarshal(rec1.Body.Bytes(), &r1)

	up2 := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav2))
	up2.Header.Set("Authorization", "Bearer "+tok)
	up2.Header.Set("X-Filename", "track2.wav")
	rec2 := httptest.NewRecorder()
	handler.ServeHTTP(rec2, up2)
	if rec2.Code != http.StatusCreated {
		t.Fatalf("upload 2 failed: %d", rec2.Code)
	}
	var r2 struct{ Track db.Track `json:"track"` }
	_ = json.Unmarshal(rec2.Body.Bytes(), &r2)

	qBody := `{"action":"replace","track_sha256s":["` + r1.Track.SHA256 + `","` + r2.Track.SHA256 + `"],"start_index":1}`
	qReq := httptest.NewRequest(http.MethodPost, "/api/player/queue", bytes.NewBufferString(qBody))
	qReq.Header.Set("Authorization", "Bearer "+tok)
	qRec := httptest.NewRecorder()
	handler.ServeHTTP(qRec, qReq)
	if qRec.Code != http.StatusOK {
		t.Fatalf("queue replace failed: %d %s", qRec.Code, qRec.Body.String())
	}
	if err := json.Unmarshal(qRec.Body.Bytes(), &st); err != nil {
		t.Fatalf("unmarshal queue state: %v", err)
	}
	if len(st.Queue) != 2 || st.QueueIndex != 1 || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != r2.Track.SHA256 {
		t.Fatalf("unexpected state after queue replace: %+v", st)
	}

	// Cover endpoint should return 404 for minimal WAV without embedded art
	covReq := httptest.NewRequest(http.MethodGet, "/api/tracks/"+r1.Track.SHA256+"/cover", nil)
	covReq.Header.Set("Authorization", "Bearer "+tok)
	covRec := httptest.NewRecorder()
	handler.ServeHTTP(covRec, covReq)
	if covRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for track without cover art, got %d", covRec.Code)
	}
}

func TestStarsAPI(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	tokAlice := loginUser(t, handler, "alice", "")
	tokBob := loginUser(t, handler, "bob", "")

	// Upload a track
	wav := makeMinimalWAV()
	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav))
	upReq.Header.Set("Authorization", "Bearer "+tokAlice)
	upReq.Header.Set("X-Filename", "starred.wav")
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d", upRec.Code)
	}
	var upResp struct{ Track db.Track `json:"track"` }
	_ = json.Unmarshal(upRec.Body.Bytes(), &upResp)
	sha := upResp.Track.SHA256

	// Alice stars the track
	starReq := httptest.NewRequest(http.MethodPut, "/api/stars/"+sha, bytes.NewBufferString(`{"starred":true}`))
	starReq.Header.Set("Authorization", "Bearer "+tokAlice)
	starRec := httptest.NewRecorder()
	handler.ServeHTTP(starRec, starReq)
	if starRec.Code != http.StatusOK {
		t.Fatalf("star failed: %d %s", starRec.Code, starRec.Body.String())
	}

	// Alice sees 1 starred track; Bob sees 0
	listReq := httptest.NewRequest(http.MethodGet, "/api/stars", nil)
	listReq.Header.Set("Authorization", "Bearer "+tokAlice)
	listRec := httptest.NewRecorder()
	handler.ServeHTTP(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("list stars failed: %d", listRec.Code)
	}
	var listResp struct{ Tracks []db.Track `json:"tracks"` }
	_ = json.Unmarshal(listRec.Body.Bytes(), &listResp)
	if len(listResp.Tracks) != 1 || listResp.Tracks[0].SHA256 != sha {
		t.Fatalf("expected alice to have 1 starred track, got %+v", listResp.Tracks)
	}

	bobReq := httptest.NewRequest(http.MethodGet, "/api/stars", nil)
	bobReq.Header.Set("Authorization", "Bearer "+tokBob)
	bobRec := httptest.NewRecorder()
	handler.ServeHTTP(bobRec, bobReq)
	var bobResp struct{ Tracks []db.Track `json:"tracks"` }
	_ = json.Unmarshal(bobRec.Body.Bytes(), &bobResp)
	if len(bobResp.Tracks) != 0 {
		t.Fatalf("expected bob to have 0 starred tracks, got %+v", bobResp.Tracks)
	}

	// Alice unstars the track
	unstarReq := httptest.NewRequest(http.MethodPut, "/api/stars/"+sha, bytes.NewBufferString(`{"starred":false}`))
	unstarReq.Header.Set("Authorization", "Bearer "+tokAlice)
	unstarRec := httptest.NewRecorder()
	handler.ServeHTTP(unstarRec, unstarReq)
	if unstarRec.Code != http.StatusOK {
		t.Fatalf("unstar failed: %d", unstarRec.Code)
	}
	listRec2 := httptest.NewRecorder()
	handler.ServeHTTP(listRec2, listReq)
	var listResp2 struct{ Tracks []db.Track `json:"tracks"` }
	_ = json.Unmarshal(listRec2.Body.Bytes(), &listResp2)
	if len(listResp2.Tracks) != 0 {
		t.Fatalf("expected 0 starred tracks after unstar, got %+v", listResp2.Tracks)
	}
}

func TestMostPlayedEndpointPerUser(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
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
	done := make(chan struct{}, 4)
	pm.SetOnTrackStarted(func(tr db.Track, username string) {
		if username != "" {
			_ = store.RecordUserTrackPlay(context.Background(), username, tr.SHA256)
		}
		done <- struct{}{}
	})
	hub := ws.NewHub(pm)
	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	handler := srv.Handler()
	defer func() {
		hub.Close()
		pm.Close()
		store.Close()
	}()

	tokAlice := loginUser(t, handler, "alice", "")
	tokBob := loginUser(t, handler, "bob", "")

	wav := makeMinimalWAV()
	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav))
	upReq.Header.Set("Authorization", "Bearer "+tokAlice)
	upReq.Header.Set("X-Filename", "played.wav")
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d %s", upRec.Code, upRec.Body.String())
	}
	var upResp struct{ Track db.Track `json:"track"` }
	_ = json.Unmarshal(upRec.Body.Bytes(), &upResp)
	sha := upResp.Track.SHA256

	// Alice plays the track twice via the HTTP player endpoint.
	for i := 0; i < 2; i++ {
		playReq := httptest.NewRequest(http.MethodPost, "/api/player/play", bytes.NewBufferString(`{"sha256":"`+sha+`"}`))
		playReq.Header.Set("Authorization", "Bearer "+tokAlice)
		playRec := httptest.NewRecorder()
		handler.ServeHTTP(playRec, playReq)
		if playRec.Code != http.StatusOK {
			t.Fatalf("play %d failed: %d %s", i+1, playRec.Code, playRec.Body.String())
		}
		<-done
	}

	reqAlice := httptest.NewRequest(http.MethodGet, "/api/tracks/most-played?limit=50", nil)
	reqAlice.Header.Set("Authorization", "Bearer "+tokAlice)
	recAlice := httptest.NewRecorder()
	handler.ServeHTTP(recAlice, reqAlice)
	if recAlice.Code != http.StatusOK {
		t.Fatalf("alice most-played failed: %d %s", recAlice.Code, recAlice.Body.String())
	}
	var respAlice struct{ Tracks []db.Track `json:"tracks"` }
	_ = json.Unmarshal(recAlice.Body.Bytes(), &respAlice)
	if len(respAlice.Tracks) != 1 || respAlice.Tracks[0].SHA256 != sha || respAlice.Tracks[0].PlayCount != 2 {
		t.Fatalf("unexpected alice most-played: %+v", respAlice.Tracks)
	}

	reqBob := httptest.NewRequest(http.MethodGet, "/api/tracks/most-played?limit=50", nil)
	reqBob.Header.Set("Authorization", "Bearer "+tokBob)
	recBob := httptest.NewRecorder()
	handler.ServeHTTP(recBob, reqBob)
	if recBob.Code != http.StatusOK {
		t.Fatalf("bob most-played failed: %d %s", recBob.Code, recBob.Body.String())
	}
	var respBob struct{ Tracks []db.Track `json:"tracks"` }
	_ = json.Unmarshal(recBob.Body.Bytes(), &respBob)
	if len(respBob.Tracks) != 0 {
		t.Fatalf("expected bob most-played empty, got %+v", respBob.Tracks)
	}
}

func TestWipeLibraryAndStaleTracks(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create user: %v", err)
	}
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))

	// Upload two tracks
	t1, _, err := libSvc.SaveUpload(ctx, bytes.NewReader(makeMinimalWAV()), "unplayed.wav", "alice")
	if err != nil {
		t.Fatalf("upload t1: %v", err)
	}
	t2, _, err := libSvc.SaveUpload(ctx, bytes.NewReader(append(makeMinimalWAV(), 0x01, 0x02)), "played.wav", "alice")
	if err != nil {
		t.Fatalf("upload t2: %v", err)
	}
	if err := store.MarkTrackPlayed(ctx, t2.SHA256); err != nil {
		t.Fatalf("MarkTrackPlayed: %v", err)
	}

	pl, err := plSvc.Create(ctx, "alice", "Mix", []string{t1.SHA256, t2.SHA256})
	if err != nil {
		t.Fatalf("create playlist: %v", err)
	}

	// Wipe stale tracks (>30d or never played): t1 should be removed, t2 kept
	deleted, err := store.WipeStaleTracks(ctx, time.Now().UTC().AddDate(0, 0, -30))
	if err != nil {
		t.Fatalf("WipeStaleTracks: %v", err)
	}
	if len(deleted) != 1 || deleted[0].SHA256 != t1.SHA256 {
		t.Fatalf("expected only t1 wiped, got %+v", deleted)
	}

	// Same-day cutoff 1 hour earlier must still keep recently played t2
	deletedSameDay, err := store.WipeStaleTracks(ctx, time.Now().UTC().Add(-1*time.Hour))
	if err != nil {
		t.Fatalf("WipeStaleTracks same-day: %v", err)
	}
	if len(deletedSameDay) != 0 {
		t.Fatalf("expected recently played t2 kept on same-day cutoff, got %+v", deletedSameDay)
	}
	if err := libSvc.DeleteTrackFiles(deleted[0].SHA256, deleted[0].Ext); err != nil {
		t.Fatalf("DeleteTrackFiles: %v", err)
	}
	if err := plSvc.PruneMissingTracks(ctx, map[string]struct{}{t1.SHA256: {}}); err != nil {
		t.Fatalf("PruneMissingTracks: %v", err)
	}

	if _, err := os.Stat(libSvc.TrackFilePath(t1.SHA256, t1.Ext)); !os.IsNotExist(err) {
		t.Fatalf("expected t1 audio file removed")
	}
	if _, err := os.Stat(libSvc.TrackFilePath(t2.SHA256, t2.Ext)); err != nil {
		t.Fatalf("expected t2 audio file preserved, got %v", err)
	}
	plAfter, err := plSvc.Get(ctx, "alice", pl.ID)
	if err != nil || len(plAfter.TrackSHA256s) != 1 || plAfter.TrackSHA256s[0] != t2.SHA256 {
		t.Fatalf("expected playlist pruned to [t2], got %+v (err=%v)", plAfter, err)
	}

	// WipeAllTracks removes remaining track while preserving user
	allDeleted, err := store.WipeAllTracks(ctx)
	if err != nil {
		t.Fatalf("WipeAllTracks: %v", err)
	}
	if len(allDeleted) != 1 || allDeleted[0].SHA256 != t2.SHA256 {
		t.Fatalf("expected t2 wiped, got %+v", allDeleted)
	}
	if _, err := store.GetUser(ctx, "alice"); err != nil {
		t.Fatalf("expected user alice preserved after wipe, got %v", err)
	}
}

func TestMultiArtistAlbumGroupingAndSearch(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	ctx := context.Background()
	if _, err := store.CreateUser(ctx, "alice", ""); err != nil {
		t.Fatalf("create user: %v", err)
	}

	tracks := []db.Track{
		// Compilation without album_artist
		{SHA256: "c1", Ext: ".mp3", OriginalFilename: "c1.mp3", Title: "Song B", Artist: "Artist 1", Album: "Club Mix", TrackNumber: 2, UploadedBy: "alice"},
		{SHA256: "c2", Ext: ".mp3", OriginalFilename: "c2.mp3", Title: "Song A", Artist: "Artist 2", Album: "Club Mix", TrackNumber: 1, UploadedBy: "alice"},
		{SHA256: "c3", Ext: ".mp3", OriginalFilename: "c3.mp3", Title: "Song C", Artist: "Artist 3", Album: "club mix", TrackNumber: 3, UploadedBy: "alice"},
		// Two distinct albums with the same name but different album_artist
		{SHA256: "g1", Ext: ".mp3", OriginalFilename: "g1.mp3", Title: "Bohemian", Artist: "Queen", Album: "Greatest Hits", AlbumArtist: "Queen", TrackNumber: 1, UploadedBy: "alice"},
		{SHA256: "g2", Ext: ".mp3", OriginalFilename: "g2.mp3", Title: "Everlong", Artist: "Foo Fighters", Album: "Greatest Hits", AlbumArtist: "Foo Fighters", TrackNumber: 1, UploadedBy: "alice"},
		// Single-artist album with differing artist casing and no album_artist
		{SHA256: "d1", Ext: ".mp3", OriginalFilename: "d1.mp3", Title: "One More Time", Artist: "Daft Punk", Album: "Discovery", TrackNumber: 1, UploadedBy: "alice"},
		{SHA256: "d2", Ext: ".mp3", OriginalFilename: "d2.mp3", Title: "Aerodynamic", Artist: "daft punk ", Album: "Discovery", TrackNumber: 2, UploadedBy: "alice"},
	}
	for _, tr := range tracks {
		if _, err := store.InsertTrack(ctx, tr); err != nil {
			t.Fatalf("insert %s: %v", tr.SHA256, err)
		}
	}

	albums, err := store.ListAlbums(ctx, "")
	if err != nil {
		t.Fatalf("ListAlbums: %v", err)
	}
	if len(albums) != 4 {
		t.Fatalf("expected 4 albums (1 Club Mix + 1 Discovery + 2 Greatest Hits), got %d: %+v", len(albums), albums)
	}
	if albums[0].TrackCount != 3 || albums[0].Artist != "Various Artists" {
		t.Fatalf("expected Club Mix with 3 tracks and Various Artists, got %+v", albums[0])
	}
	if albums[0].Tracks[0].TrackNumber != 1 || albums[0].Tracks[1].TrackNumber != 2 || albums[0].Tracks[2].TrackNumber != 3 {
		t.Fatalf("expected Club Mix tracks sorted by track_number, got %+v", albums[0].Tracks)
	}
	if albums[1].Album != "Discovery" || albums[1].Artist != "Daft Punk" || albums[1].TrackCount != 2 {
		t.Fatalf("expected Discovery with 2 tracks and artist Daft Punk, got %+v", albums[1])
	}

	// Search must also keep Club Mix as 1 album, not 3 single-song entries
	sr, err := store.Search(ctx, "alice", "Club", "", "", "")
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(sr.Albums) != 1 || sr.Albums[0].TrackCount != 3 {
		t.Fatalf("expected 1 Club Mix album in search with 3 tracks, got %+v", sr.Albums)
	}
}

func TestPlaylistManualReorderPersistence(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	tok := loginUser(t, handler, "alice", "")

	// Upload 3 distinct tracks
	var shas []string
	for i := 0; i < 3; i++ {
		wav := append(makeMinimalWAV(), byte(i+1), byte(i+2))
		var body bytes.Buffer
		mw := multipart.NewWriter(&body)
		fw, _ := mw.CreateFormFile("file", fmt.Sprintf("track%d.wav", i))
		_, _ = fw.Write(wav)
		mw.Close()

		req := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", &body)
		req.Header.Set("Authorization", "Bearer "+tok)
		req.Header.Set("Content-Type", mw.FormDataContentType())
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusCreated {
			t.Fatalf("upload %d status=%d body=%s", i, rec.Code, rec.Body.String())
		}
		var uploadResp struct {
			Track db.Track `json:"track"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &uploadResp)
		shas = append(shas, uploadResp.Track.SHA256)
	}

	// Create playlist in [0, 1, 2] order
	createBody, _ := json.Marshal(map[string]any{"name": "Ordered", "track_sha256s": shas})
	createReq := httptest.NewRequest(http.MethodPost, "/api/playlists", bytes.NewReader(createBody))
	createReq.Header.Set("Authorization", "Bearer "+tok)
	createRec := httptest.NewRecorder()
	handler.ServeHTTP(createRec, createReq)
	if createRec.Code != http.StatusCreated {
		t.Fatalf("create playlist status=%d body=%s", createRec.Code, createRec.Body.String())
	}
	var created playlist.PlaylistDetail
	_ = json.Unmarshal(createRec.Body.Bytes(), &created)

	// Reorder to [2, 0, 1]
	reordered := []string{shas[2], shas[0], shas[1]}
	putBody, _ := json.Marshal(map[string]any{"track_sha256s": reordered})
	putReq := httptest.NewRequest(http.MethodPut, "/api/playlists/"+created.ID, bytes.NewReader(putBody))
	putReq.Header.Set("Authorization", "Bearer "+tok)
	putRec := httptest.NewRecorder()
	handler.ServeHTTP(putRec, putReq)
	if putRec.Code != http.StatusOK {
		t.Fatalf("reorder playlist status=%d body=%s", putRec.Code, putRec.Body.String())
	}

	// Fetch playlist and verify persisted order
	getReq := httptest.NewRequest(http.MethodGet, "/api/playlists/"+created.ID, nil)
	getReq.Header.Set("Authorization", "Bearer "+tok)
	getRec := httptest.NewRecorder()
	handler.ServeHTTP(getRec, getReq)
	if getRec.Code != http.StatusOK {
		t.Fatalf("get playlist status=%d body=%s", getRec.Code, getRec.Body.String())
	}
	var got playlist.PlaylistDetail
	_ = json.Unmarshal(getRec.Body.Bytes(), &got)
	if len(got.Tracks) != 3 || got.Tracks[0].SHA256 != shas[2] || got.Tracks[1].SHA256 != shas[0] || got.Tracks[2].SHA256 != shas[1] {
		t.Fatalf("expected reordered tracks %v, got %+v", reordered, got.Tracks)
	}
}

func TestCDEndpointsPlaySettingsAndEject(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()
	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		if strings.HasPrefix(tr.SHA256, "cd:") {
			return "cdda://" + strings.TrimPrefix(tr.SHA256, "cd:")
		}
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()

	drive := cd.NewMockDrive("/dev/mock0", cd.TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []cd.TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	})
	mbSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.NotFound(w, r)
	}))
	defer mbSrv.Close()
	meta := cd.NewMetadataClientWithURLs(filepath.Join(dir, "cd_cache"), mbSrv.URL, mbSrv.URL, mbSrv.Client())
	cdSvc := cd.NewService(store, libSvc, pm, config.Config{
		DataDir:         dir,
		FFmpegPath:      "ffmpeg",
		CDDevice:        "auto",
		CDImportFormat:  "opus",
		CDImportBitrate: 160,
		CDImportTag:     "CD-Import",
	}, drive, meta)
	defer cdSvc.Close()

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetCDService(cdSvc)
	handler := srv.Handler()

	tok := loginUser(t, handler, "alice", "")

	// 1. GET /api/cd/state
	req := httptest.NewRequest(http.MethodGet, "/api/cd/state", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/cd/state status=%d body=%s", rec.Code, rec.Body.String())
	}
	var st cd.CDState
	if err := json.Unmarshal(rec.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode cd state: %v", err)
	}
	if !st.DriveAvailable || !st.DiscPresent || len(st.Tracks) != 2 {
		t.Fatalf("unexpected cd state: %+v", st)
	}

	// 2. PUT & GET /api/cd/settings
	putReq := httptest.NewRequest(http.MethodPut, "/api/cd/settings", bytes.NewBufferString(`{"format":"m4a","bitrate_kbps":192,"tag":"Album-Rip","device":"auto"}`))
	putReq.Header.Set("Authorization", "Bearer "+tok)
	putRec := httptest.NewRecorder()
	handler.ServeHTTP(putRec, putReq)
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT /api/cd/settings status=%d body=%s", putRec.Code, putRec.Body.String())
	}
	var setResp cd.ImportSettings
	_ = json.Unmarshal(putRec.Body.Bytes(), &setResp)
	if setResp.Format != "m4a" || setResp.BitrateKbps != 192 || setResp.Tag != "Album-Rip" {
		t.Fatalf("unexpected cd settings: %+v", setResp)
	}

	// 3. POST /api/cd/play
	playReq := httptest.NewRequest(http.MethodPost, "/api/cd/play", bytes.NewBufferString(`{"track_number":2}`))
	playReq.Header.Set("Authorization", "Bearer "+tok)
	playRec := httptest.NewRecorder()
	handler.ServeHTTP(playRec, playReq)
	if playRec.Code != http.StatusOK {
		t.Fatalf("POST /api/cd/play status=%d body=%s", playRec.Code, playRec.Body.String())
	}
	var pSt player.State
	_ = json.Unmarshal(playRec.Body.Bytes(), &pSt)
	if pSt.Status != player.StatusPlaying || pSt.CurrentTrack == nil || pSt.CurrentTrack.TrackNumber != 2 {
		t.Fatalf("unexpected player state after CD play: %+v", pSt)
	}

	// 4. POST /api/cd/eject
	ejectReq := httptest.NewRequest(http.MethodPost, "/api/cd/eject", nil)
	ejectReq.Header.Set("Authorization", "Bearer "+tok)
	ejectRec := httptest.NewRecorder()
	handler.ServeHTTP(ejectRec, ejectReq)
	if ejectRec.Code != http.StatusOK {
		t.Fatalf("POST /api/cd/eject status=%d body=%s", ejectRec.Code, ejectRec.Body.String())
	}
	var ejectedSt cd.CDState
	_ = json.Unmarshal(ejectRec.Body.Bytes(), &ejectedSt)
	if ejectedSt.DiscPresent {
		t.Fatal("expected DiscPresent=false after eject")
	}
}

func TestCDResetEndpoint(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()

	toc := cd.TOC{
		FirstTrack: 1,
		LastTrack:  2,
		LeadoutLBA: 300,
		Tracks: []cd.TOCTrack{
			{Number: 1, StartLBA: 0, EndLBA: 150, IsAudio: true},
			{Number: 2, StartLBA: 150, EndLBA: 300, IsAudio: true},
		},
	}
	discID, err := cd.ComputeDiscID(toc)
	if err != nil {
		t.Fatalf("ComputeDiscID: %v", err)
	}

	mbSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/ws/2/discid/"+discID {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"id": "` + discID + `",
				"releases": [{
					"id": "rel-bad",
					"title": "Wrong Album",
					"date": "2022",
					"artist-credit": [{"name": "Wrong Artist", "joinphrase": ""}],
					"media": [{
						"track-count": 2,
						"discs": [{"id": "` + discID + `"}],
						"tracks": [
							{"position": 1, "title": "Wrong Track 1"},
							{"position": 2, "title": "Wrong Track 2"}
						]
					}]
				}]
			}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer mbSrv.Close()

	drive := cd.NewMockDrive("/dev/mock0", toc)
	meta := cd.NewMetadataClientWithURLs(filepath.Join(dir, "cd_cache"), mbSrv.URL+"/ws/2", mbSrv.URL+"/caa", mbSrv.Client())
	cdSvc := cd.NewService(store, libSvc, pm, config.Config{DataDir: dir, FFmpegPath: "ffmpeg"}, drive, meta)
	defer cdSvc.Close()

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if cdSvc.State().MetadataStatus == "found" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetCDService(cdSvc)
	handler := srv.Handler()
	tok := loginUser(t, handler, "alice", "")

	resetReq := httptest.NewRequest(http.MethodPost, "/api/cd/reset", nil)
	resetReq.Header.Set("Authorization", "Bearer "+tok)
	resetRec := httptest.NewRecorder()
	handler.ServeHTTP(resetRec, resetReq)
	if resetRec.Code != http.StatusOK {
		t.Fatalf("POST /api/cd/reset status=%d body=%s", resetRec.Code, resetRec.Body.String())
	}

	var resetSt cd.CDState
	if err := json.Unmarshal(resetRec.Body.Bytes(), &resetSt); err != nil {
		t.Fatalf("decode reset state: %v", err)
	}
	if resetSt.MetadataStatus != "not_found" || resetSt.Album != "" || resetSt.Artist != "" ||
		len(resetSt.Tracks) != 2 || resetSt.Tracks[0].Title != "Track 1" || resetSt.Tracks[1].Title != "Track 2" {
		t.Fatalf("unexpected reset CD state: %+v", resetSt)
	}

	// Eject disc, then POST /api/cd/reset should return 404.
	_ = cdSvc.Eject()
	noDiscReq := httptest.NewRequest(http.MethodPost, "/api/cd/reset", nil)
	noDiscReq.Header.Set("Authorization", "Bearer "+tok)
	noDiscRec := httptest.NewRecorder()
	handler.ServeHTTP(noDiscRec, noDiscReq)
	if noDiscRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 after eject, got %d body=%s", noDiscRec.Code, noDiscRec.Body.String())
	}
}

func TestPlayPlaylistStartIndexAndLyricsEndpoint(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()

	lrcHits := 0
	mockLRCLib := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		lrcHits++
		_ = json.NewEncoder(w).Encode(map[string]any{
			"syncedLyrics": "[00:02.00] Line one",
			"plainLyrics":  "Line one",
		})
	}))
	defer mockLRCLib.Close()

	lyricsSvc := lyrics.NewService(store, mockLRCLib.URL, libSvc.TrackFilePath, mockLRCLib.Client())
	lyricsSvc.SetMinInterval(0)
	defer lyricsSvc.Close()

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetLyricsService(lyricsSvc)
	handler := srv.Handler()

	tok := loginUser(t, handler, "alice", "")

	// Seed two tracks directly in DB + playlist
	ctx := context.Background()
	tr1 := db.Track{
		SHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
		Ext: ".wav", OriginalFilename: "one.wav", Title: "One", Artist: "Artist A", Album: "Album", DurationMs: 10000, UploadedBy: "alice",
	}
	tr2 := db.Track{
		SHA256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
		Ext: ".wav", OriginalFilename: "two.wav", Title: "Two", Artist: "Artist B", Album: "Album", DurationMs: 10000, UploadedBy: "alice",
	}
	if _, err := store.InsertTrack(ctx, tr1); err != nil {
		t.Fatalf("insert tr1: %v", err)
	}
	if _, err := store.InsertTrack(ctx, tr2); err != nil {
		t.Fatalf("insert tr2: %v", err)
	}
	// Write dummy wav files so player can open them if needed
	wav := makeMinimalWAV()
	_ = os.WriteFile(libSvc.TrackFilePath(tr1.SHA256, tr1.Ext), wav, 0o644)
	_ = os.WriteFile(libSvc.TrackFilePath(tr2.SHA256, tr2.Ext), wav, 0o644)

	pl, err := plSvc.Create(ctx, "alice", "My Mix", []string{tr1.SHA256, tr2.SHA256})
	if err != nil {
		t.Fatalf("create playlist: %v", err)
	}

	// 1. Play playlist starting at index 1
	playReq := httptest.NewRequest(http.MethodPost, "/api/playlists/"+pl.ID+"/play", bytes.NewBufferString(`{"replace_queue":true,"start_index":1}`))
	playReq.Header.Set("Authorization", "Bearer "+tok)
	playRec := httptest.NewRecorder()
	handler.ServeHTTP(playRec, playReq)
	if playRec.Code != http.StatusOK {
		t.Fatalf("POST /api/playlists/%s/play status=%d body=%s", pl.ID, playRec.Code, playRec.Body.String())
	}
	var st player.State
	if err := json.Unmarshal(playRec.Body.Bytes(), &st); err != nil {
		t.Fatalf("decode player state: %v", err)
	}
	if st.QueueIndex != 1 || len(st.Queue) != 2 || st.CurrentTrack == nil || st.CurrentTrack.SHA256 != tr2.SHA256 {
		t.Fatalf("expected queue index 1 playing tr2, got idx=%d len=%d current=%+v", st.QueueIndex, len(st.Queue), st.CurrentTrack)
	}

	// 2. GET /api/tracks/{sha256}/lyrics
	lrcReq := httptest.NewRequest(http.MethodGet, "/api/tracks/"+tr1.SHA256+"/lyrics", nil)
	lrcReq.Header.Set("Authorization", "Bearer "+tok)
	lrcRec := httptest.NewRecorder()
	handler.ServeHTTP(lrcRec, lrcReq)
	if lrcRec.Code != http.StatusOK {
		t.Fatalf("GET lyrics status=%d body=%s", lrcRec.Code, lrcRec.Body.String())
	}
	var lrcResp db.TrackLyrics
	if err := json.Unmarshal(lrcRec.Body.Bytes(), &lrcResp); err != nil {
		t.Fatalf("decode lyrics: %v", err)
	}
	if lrcResp.Status != "found" || lrcResp.SyncedLyrics != "[00:02.00] Line one" {
		t.Fatalf("unexpected lyrics response: %+v", lrcResp)
	}

	// Cached hit on second request
	lrcReq2 := httptest.NewRequest(http.MethodGet, "/api/tracks/"+tr1.SHA256+"/lyrics", nil)
	lrcReq2.Header.Set("Authorization", "Bearer "+tok)
	lrcRec2 := httptest.NewRecorder()
	handler.ServeHTTP(lrcRec2, lrcReq2)
	if lrcRec2.Code != http.StatusOK || lrcHits != 1 {
		t.Fatalf("expected cached lyrics with 1 upstream hit, got status=%d hits=%d", lrcRec2.Code, lrcHits)
	}

	// refresh=1 triggers upstream re-fetch
	lrcReq3 := httptest.NewRequest(http.MethodGet, "/api/tracks/"+tr1.SHA256+"/lyrics?refresh=1", nil)
	lrcReq3.Header.Set("Authorization", "Bearer "+tok)
	lrcRec3 := httptest.NewRecorder()
	handler.ServeHTTP(lrcRec3, lrcReq3)
	if lrcRec3.Code != http.StatusOK || lrcHits != 2 {
		t.Fatalf("expected refresh=1 to hit upstream, got status=%d hits=%d", lrcRec3.Code, lrcHits)
	}

	// Unknown SHA returns 404
	missingReq := httptest.NewRequest(http.MethodGet, "/api/tracks/0000000000000000000000000000000000000000000000000000000000000000/lyrics", nil)
	missingReq.Header.Set("Authorization", "Bearer "+tok)
	missingRec := httptest.NewRecorder()
	handler.ServeHTTP(missingRec, missingReq)
	if missingRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for unknown track lyrics, got %d", missingRec.Code)
	}
}

func TestRadioEndpointsSearchFavoritesPlayAndFavicon(t *testing.T) {
	dir := t.TempDir()
	pngStub := []byte{0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a}

	var radioMock *httptest.Server
	radioMock = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/json/countries":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`[{"name":"Germany","iso_3166_1":"DE","stationcount":100},{"name":"United States","iso_3166_1":"US","stationcount":200}]`))
		case "/json/stations/search":
			w.Header().Set("Content-Type", "application/json")
			cc := r.URL.Query().Get("countrycode")
			if cc == "DE" {
				_, _ = fmt.Fprintf(w, `[{"stationuuid":"de-uuid","name":"DLF Kultur","url_resolved":"https://stream.example.de/dlf.mp3","favicon":"%s/icon.png","country":"Germany","countrycode":"DE","tags":"culture,news","codec":"MP3","bitrate":128,"clickcount":50}]`, radioMock.URL)
			} else {
				_, _ = fmt.Fprintf(w, `[{"stationuuid":"us-uuid","name":"SomaFM Groove","url_resolved":"https://stream.example.com/groove.mp3","favicon":"%s/icon.png","country":"United States","countrycode":"US","tags":"ambient","codec":"AAC","bitrate":128,"clickcount":100}]`, radioMock.URL)
			}
		case "/icon.png":
			w.Header().Set("Content-Type", "image/png")
			_, _ = w.Write(pngStub)
		default:
			http.NotFound(w, r)
		}
	}))
	defer radioMock.Close()

	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		if strings.HasPrefix(tr.SHA256, "radio:") {
			return "radio://" + strings.TrimPrefix(tr.SHA256, "radio:")
		}
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()

	cfg := config.Config{
		DataDir:         dir,
		RadioAPIBaseURL: radioMock.URL,
	}
	radioSvc := radio.NewService(store, pm, cfg, radioMock.Client())

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetRadioService(radioSvc)
	handler := srv.Handler()

	aliceTok := loginUser(t, handler, "alice", "")
	bobTok := loginUser(t, handler, "bob", "")

	// 1. Country-scoped search
	req := httptest.NewRequest(http.MethodGet, "/api/radio/search?scope=country&country=DE&q=DLF", nil)
	req.Header.Set("Authorization", "Bearer "+aliceTok)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/radio/search status=%d body=%s", rec.Code, rec.Body.String())
	}
	var searchResp struct {
		Stations []db.RadioStation `json:"stations"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &searchResp); err != nil {
		t.Fatalf("decode search: %v", err)
	}
	if len(searchResp.Stations) != 1 || searchResp.Stations[0].StationUUID != "de-uuid" {
		t.Fatalf("unexpected country search stations: %+v", searchResp.Stations)
	}

	// 2. International search
	reqIntl := httptest.NewRequest(http.MethodGet, "/api/radio/search?scope=international&q=SomaFM", nil)
	reqIntl.Header.Set("Authorization", "Bearer "+aliceTok)
	recIntl := httptest.NewRecorder()
	handler.ServeHTTP(recIntl, reqIntl)
	if recIntl.Code != http.StatusOK {
		t.Fatalf("GET /api/radio/search intl status=%d", recIntl.Code)
	}
	var intlResp struct {
		Stations []db.RadioStation `json:"stations"`
	}
	_ = json.Unmarshal(recIntl.Body.Bytes(), &intlResp)
	if len(intlResp.Stations) != 1 || intlResp.Stations[0].StationUUID != "us-uuid" {
		t.Fatalf("unexpected international search stations: %+v", intlResp.Stations)
	}

	// 3. Countries endpoint
	cReq := httptest.NewRequest(http.MethodGet, "/api/radio/countries", nil)
	cReq.Header.Set("Authorization", "Bearer "+aliceTok)
	cRec := httptest.NewRecorder()
	handler.ServeHTTP(cRec, cReq)
	if cRec.Code != http.StatusOK || !strings.Contains(cRec.Body.String(), `"DE"`) {
		t.Fatalf("GET /api/radio/countries failed: %d %s", cRec.Code, cRec.Body.String())
	}

	// 4. Add & list favourites (with per-user isolation)
	stJSON, _ := json.Marshal(searchResp.Stations[0])
	putReq := httptest.NewRequest(http.MethodPut, "/api/radio/favorites/de-uuid", bytes.NewReader(stJSON))
	putReq.Header.Set("Authorization", "Bearer "+aliceTok)
	putRec := httptest.NewRecorder()
	handler.ServeHTTP(putRec, putReq)
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT favorite failed: %d %s", putRec.Code, putRec.Body.String())
	}

	favReq := httptest.NewRequest(http.MethodGet, "/api/radio/favorites", nil)
	favReq.Header.Set("Authorization", "Bearer "+aliceTok)
	favRec := httptest.NewRecorder()
	handler.ServeHTTP(favRec, favReq)
	var favResp struct {
		Stations []db.RadioStation `json:"stations"`
	}
	_ = json.Unmarshal(favRec.Body.Bytes(), &favResp)
	if len(favResp.Stations) != 1 || favResp.Stations[0].Name != "DLF Kultur" {
		t.Fatalf("unexpected alice favorites: %+v", favResp.Stations)
	}

	bobFavReq := httptest.NewRequest(http.MethodGet, "/api/radio/favorites", nil)
	bobFavReq.Header.Set("Authorization", "Bearer "+bobTok)
	bobFavRec := httptest.NewRecorder()
	handler.ServeHTTP(bobFavRec, bobFavReq)
	var bobFavResp struct {
		Stations []db.RadioStation `json:"stations"`
	}
	_ = json.Unmarshal(bobFavRec.Body.Bytes(), &bobFavResp)
	if len(bobFavResp.Stations) != 0 {
		t.Fatalf("expected bob favorites empty, got %+v", bobFavResp.Stations)
	}

	// 5. Play radio station with queue
	playPayload, _ := json.Marshal(map[string]any{
		"station":        searchResp.Stations[0],
		"queue_stations": []db.RadioStation{searchResp.Stations[0], intlResp.Stations[0]},
	})
	playReq := httptest.NewRequest(http.MethodPost, "/api/radio/play", bytes.NewReader(playPayload))
	playReq.Header.Set("Authorization", "Bearer "+aliceTok)
	playRec := httptest.NewRecorder()
	handler.ServeHTTP(playRec, playReq)
	if playRec.Code != http.StatusOK {
		t.Fatalf("POST /api/radio/play failed: %d %s", playRec.Code, playRec.Body.String())
	}
	var pState player.State
	_ = json.Unmarshal(playRec.Body.Bytes(), &pState)
	if pState.Status != player.StatusPlaying || pState.CurrentTrack == nil || pState.CurrentTrack.SHA256 != "radio:de-uuid" || len(pState.Queue) != 2 {
		t.Fatalf("unexpected player state after radio play: %+v", pState)
	}

	// 6. Switching to queued radio station via /api/player/play works
	switchReq := httptest.NewRequest(http.MethodPost, "/api/player/play", bytes.NewBufferString(`{"sha256":"radio:us-uuid"}`))
	switchReq.Header.Set("Authorization", "Bearer "+aliceTok)
	switchRec := httptest.NewRecorder()
	handler.ServeHTTP(switchRec, switchReq)
	if switchRec.Code != http.StatusOK {
		t.Fatalf("POST /api/player/play radio:us-uuid failed: %d %s", switchRec.Code, switchRec.Body.String())
	}
	_ = json.Unmarshal(switchRec.Body.Bytes(), &pState)
	if pState.CurrentTrack == nil || pState.CurrentTrack.SHA256 != "radio:us-uuid" {
		t.Fatalf("expected switched radio:us-uuid, got %+v", pState.CurrentTrack)
	}

	// 7. Favicon proxy caches & serves PNG
	iconReq := httptest.NewRequest(http.MethodGet, "/api/radio/stations/de-uuid/favicon", nil)
	iconReq.Header.Set("Authorization", "Bearer "+aliceTok)
	iconRec := httptest.NewRecorder()
	handler.ServeHTTP(iconRec, iconReq)
	if iconRec.Code != http.StatusOK || iconRec.Header().Get("Content-Type") != "image/png" || !bytes.Equal(iconRec.Body.Bytes(), pngStub) {
		t.Fatalf("favicon proxy failed: status=%d ct=%q len=%d", iconRec.Code, iconRec.Header().Get("Content-Type"), iconRec.Body.Len())
	}

	// 8. Delete favourite
	delReq := httptest.NewRequest(http.MethodDelete, "/api/radio/favorites/de-uuid", nil)
	delReq.Header.Set("Authorization", "Bearer "+aliceTok)
	delRec := httptest.NewRecorder()
	handler.ServeHTTP(delRec, delReq)
	if delRec.Code != http.StatusOK {
		t.Fatalf("DELETE favorite failed: %d %s", delRec.Code, delRec.Body.String())
	}
}

func TestDeleteTracksAndAlbumsEndpoints(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()
	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	handler := srv.Handler()

	ctx := context.Background()
	tok, _, err := authSvc.LoginOrRegister(ctx, "alice", "secret")
	if err != nil {
		t.Fatalf("register alice: %v", err)
	}

	// Create 4 tracks across 2 albums.
	insertTrack := func(sha, album, albumArtist, title string) db.Track {
		t.Helper()
		path := libSvc.TrackFilePath(sha, ".wav")
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, makeMinimalWAV(), 0o644); err != nil {
			t.Fatal(err)
		}
		tr, err := store.InsertTrack(ctx, db.Track{
			SHA256:           sha,
			Ext:              ".wav",
			OriginalFilename: title + ".wav",
			Title:            title,
			Artist:           "Artist",
			Album:            album,
			AlbumArtist:      albumArtist,
			DurationMs:       1000,
			FileSize:         44,
			UploadedBy:       "alice",
		})
		if err != nil {
			t.Fatalf("InsertTrack %s: %v", sha, err)
		}
		return tr
	}

	t1 := insertTrack("1111", "Album One", "Artist A", "Track 1")
	t2 := insertTrack("2222", "Album One", "Artist A", "Track 2")
	t3 := insertTrack("3333", "Album Two", "Artist B", "Track 3")
	t4 := insertTrack("4444", "Album Two", "Artist B", "Track 4")

	pl, err := plSvc.Create(ctx, "alice", "Mix", []string{t1.SHA256, t2.SHA256, t3.SHA256, t4.SHA256})
	if err != nil {
		t.Fatalf("create playlist: %v", err)
	}
	if err := pm.ReplaceQueueAndPlayAt([]db.Track{t1, t2, t3, t4}, 0); err != nil {
		t.Fatalf("ReplaceQueueAndPlayAt: %v", err)
	}

	// 1. Delete single track via DELETE /api/tracks/{sha256}
	healthReq := httptest.NewRequest(http.MethodGet, "/api/health", nil)
	healthRec := httptest.NewRecorder()
	handler.ServeHTTP(healthRec, healthReq)
	if healthRec.Code != http.StatusOK {
		t.Fatalf("GET /api/health failed: %d", healthRec.Code)
	}
	var healthBody map[string]any
	if err := json.Unmarshal(healthRec.Body.Bytes(), &healthBody); err != nil {
		t.Fatalf("decode health: %v", err)
	}
	if healthBody["version"] != server.ServerVersion {
		t.Fatalf("expected health version %q, got %v", server.ServerVersion, healthBody["version"])
	}

	req1 := httptest.NewRequest(http.MethodDelete, "/api/tracks/1111", nil)
	req1.Header.Set("Authorization", "Bearer "+tok)
	rec1 := httptest.NewRecorder()
	handler.ServeHTTP(rec1, req1)
	if rec1.Code != http.StatusOK {
		t.Fatalf("DELETE /api/tracks/1111 failed: %d %s", rec1.Code, rec1.Body.String())
	}
	if _, err := os.Stat(libSvc.TrackFilePath("1111", ".wav")); !os.IsNotExist(err) {
		t.Fatalf("expected 1111 file removed")
	}

	// Deleting again returns 404.
	req404 := httptest.NewRequest(http.MethodDelete, "/api/tracks/1111", nil)
	req404.Header.Set("Authorization", "Bearer "+tok)
	rec404 := httptest.NewRecorder()
	handler.ServeHTTP(rec404, req404)
	if rec404.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for already deleted track, got %d", rec404.Code)
	}

	// 2. Delete album via POST /api/albums/delete (removes remaining t2 from Album One).
	albumBody := bytes.NewBufferString(`{"album":"Album One","album_artist":"Artist A"}`)
	reqAlb := httptest.NewRequest(http.MethodPost, "/api/albums/delete", albumBody)
	reqAlb.Header.Set("Authorization", "Bearer "+tok)
	reqAlb.Header.Set("Content-Type", "application/json")
	recAlb := httptest.NewRecorder()
	handler.ServeHTTP(recAlb, reqAlb)
	if recAlb.Code != http.StatusOK {
		t.Fatalf("POST /api/albums/delete failed: %d %s", recAlb.Code, recAlb.Body.String())
	}
	if _, err := os.Stat(libSvc.TrackFilePath("2222", ".wav")); !os.IsNotExist(err) {
		t.Fatalf("expected 2222 file removed with album")
	}

	// 3. Batch delete via POST /api/tracks/delete (removes t3, keeps t4).
	batchBody := bytes.NewBufferString(`{"sha256s":["3333"]}`)
	reqBatch := httptest.NewRequest(http.MethodPost, "/api/tracks/delete", batchBody)
	reqBatch.Header.Set("Authorization", "Bearer "+tok)
	reqBatch.Header.Set("Content-Type", "application/json")
	recBatch := httptest.NewRecorder()
	handler.ServeHTTP(recBatch, reqBatch)
	if recBatch.Code != http.StatusOK {
		t.Fatalf("POST /api/tracks/delete failed: %d %s", recBatch.Code, recBatch.Body.String())
	}

	// Playlist should be pruned down to [4444], and player queue should only have 4444.
	plAfter, err := plSvc.Get(ctx, "alice", pl.ID)
	if err != nil || len(plAfter.TrackSHA256s) != 1 || plAfter.TrackSHA256s[0] != "4444" {
		t.Fatalf("expected playlist pruned to [4444], got %+v (err=%v)", plAfter, err)
	}
	if st := pm.State(); len(st.Queue) != 1 || st.Queue[0].SHA256 != "4444" {
		t.Fatalf("expected player queue pruned to [4444], got %+v", st.Queue)
	}
}

func TestDownloadTrack(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	aliceTok := loginUser(t, handler, "alice", "")
	wavBytes := makeMinimalWAV()
	sum := sha256.Sum256(wavBytes)
	sumHex := hex.EncodeToString(sum[:])

	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wavBytes))
	upReq.Header.Set("Authorization", "Bearer "+aliceTok)
	upReq.Header.Set("X-Filename", "Chill_Beat.wav")
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d %s", upRec.Code, upRec.Body.String())
	}

	// Unauthenticated download -> 401
	unauthReq := httptest.NewRequest(http.MethodGet, "/api/tracks/"+sumHex+"/download", nil)
	unauthRec := httptest.NewRecorder()
	handler.ServeHTTP(unauthRec, unauthReq)
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 without auth, got %d", unauthRec.Code)
	}

	// Unknown sha -> 404
	missReq := httptest.NewRequest(http.MethodGet, "/api/tracks/"+strings.Repeat("0", 64)+"/download", nil)
	missReq.Header.Set("Authorization", "Bearer "+aliceTok)
	missRec := httptest.NewRecorder()
	handler.ServeHTTP(missRec, missReq)
	if missRec.Code != http.StatusNotFound {
		t.Fatalf("expected 404 for unknown sha, got %d", missRec.Code)
	}

	// Valid download -> 200 with exact bytes, headers & sha256
	dlReq := httptest.NewRequest(http.MethodGet, "/api/tracks/"+sumHex+"/download", nil)
	dlReq.Header.Set("Authorization", "Bearer "+aliceTok)
	dlRec := httptest.NewRecorder()
	handler.ServeHTTP(dlRec, dlReq)
	if dlRec.Code != http.StatusOK {
		t.Fatalf("download failed: %d %s", dlRec.Code, dlRec.Body.String())
	}
	if !bytes.Equal(dlRec.Body.Bytes(), wavBytes) {
		t.Fatalf("downloaded bytes differ from uploaded bytes: got %d, want %d", dlRec.Body.Len(), len(wavBytes))
	}
	gotSum := sha256.Sum256(dlRec.Body.Bytes())
	if hex.EncodeToString(gotSum[:]) != sumHex {
		t.Fatalf("downloaded sha mismatch")
	}
	if gotLen := dlRec.Header().Get("Content-Length"); gotLen != fmt.Sprintf("%d", len(wavBytes)) {
		t.Fatalf("expected Content-Length %d, got %q", len(wavBytes), gotLen)
	}
	disp := dlRec.Header().Get("Content-Disposition")
	if !strings.Contains(disp, "attachment") || !strings.Contains(disp, "Chill_Beat.wav") {
		t.Fatalf("unexpected Content-Disposition: %q", disp)
	}
	if ct := dlRec.Header().Get("Content-Type"); ct != "audio/wav" {
		t.Fatalf("expected Content-Type audio/wav, got %q", ct)
	}
	if gotSha := dlRec.Header().Get("X-Track-SHA256"); gotSha != sumHex {
		t.Fatalf("expected X-Track-SHA256 %q, got %q", sumHex, gotSha)
	}
}

func TestWebUIServingAndSPAFallback(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop")
	srv.SetWebFS(fstest.MapFS{
		"index.html":   {Data: []byte("<html><body>DropDeck Web</body></html>")},
		"main.dart.js": {Data: []byte("console.log('dropdeck');")},
	})
	handler := srv.Handler()

	// Root serves index.html with Cache-Control: no-cache
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET / status: got %d, want 200", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "DropDeck Web") {
		t.Fatalf("GET / body mismatch: %q", rec.Body.String())
	}
	if cc := rec.Header().Get("Cache-Control"); cc != "no-cache" {
		t.Fatalf("GET / Cache-Control: got %q, want no-cache", cc)
	}

	// Static asset serves exact file
	assetReq := httptest.NewRequest(http.MethodGet, "/main.dart.js", nil)
	assetRec := httptest.NewRecorder()
	handler.ServeHTTP(assetRec, assetReq)
	if assetRec.Code != http.StatusOK {
		t.Fatalf("GET /main.dart.js status: got %d, want 200", assetRec.Code)
	}
	if !strings.Contains(assetRec.Body.String(), "console.log('dropdeck')") {
		t.Fatalf("GET /main.dart.js body mismatch: %q", assetRec.Body.String())
	}

	// Unknown non-/api/ path falls back to index.html for SPA routing
	spaReq := httptest.NewRequest(http.MethodGet, "/playlists/123", nil)
	spaRec := httptest.NewRecorder()
	handler.ServeHTTP(spaRec, spaReq)
	if spaRec.Code != http.StatusOK {
		t.Fatalf("GET /playlists/123 status: got %d, want 200", spaRec.Code)
	}
	if !strings.Contains(spaRec.Body.String(), "DropDeck Web") {
		t.Fatalf("GET /playlists/123 body mismatch: %q", spaRec.Body.String())
	}

	// /api/ routes are never shadowed by SPA fallback
	apiReq := httptest.NewRequest(http.MethodGet, "/api/health", nil)
	apiRec := httptest.NewRecorder()
	handler.ServeHTTP(apiRec, apiReq)
	if apiRec.Code != http.StatusOK || !strings.Contains(apiRec.Body.String(), `"status":"ok"`) {
		t.Fatalf("GET /api/health unexpected: %d %s", apiRec.Code, apiRec.Body.String())
	}

	unknownAPIReq := httptest.NewRequest(http.MethodGet, "/api/does-not-exist", nil)
	unknownAPIRec := httptest.NewRecorder()
	handler.ServeHTTP(unknownAPIRec, unknownAPIReq)
	if unknownAPIRec.Code != http.StatusUnauthorized {
		t.Fatalf("GET /api/does-not-exist expected 401 from auth middleware, got %d", unknownAPIRec.Code)
	}
}

func TestLibraryStatsEndpoint(t *testing.T) {
	dir := t.TempDir()
	store, err := db.Open(filepath.Join(dir, "dropdeck.db"))
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	defer store.Close()
	authSvc := auth.NewService(store, filepath.Join(dir, "users"))
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"), filepath.Join(dir, "covers"))
	if err != nil {
		t.Fatalf("init library: %v", err)
	}
	plSvc := playlist.NewService(store, filepath.Join(dir, "users"))
	pm := player.NewManager(player.NewNoopBackend(), func(tr db.Track) string {
		return libSvc.TrackFilePath(tr.SHA256, tr.Ext)
	})
	defer pm.Close()
	hub := ws.NewHub(pm)
	defer hub.Close()
	handler := server.New(store, authSvc, libSvc, plSvc, pm, hub, "noop").Handler()

	tok := loginUser(t, handler, "alice", "")

	// Upload two distinct tracks
	wav1 := makeMinimalWAV()
	wav2 := append(makeMinimalWAV(), 0x00, 0x00)
	up1 := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav1))
	up1.Header.Set("Authorization", "Bearer "+tok)
	up1.Header.Set("X-Filename", "one.wav")
	rec1 := httptest.NewRecorder()
	handler.ServeHTTP(rec1, up1)
	if rec1.Code != http.StatusCreated && rec1.Code != http.StatusOK {
		t.Fatalf("upload 1 failed: %d %s", rec1.Code, rec1.Body.String())
	}
	var upResp struct {
		Track db.Track `json:"track"`
	}
	if err := json.Unmarshal(rec1.Body.Bytes(), &upResp); err != nil {
		t.Fatalf("unmarshal t1: %v", err)
	}
	t1 := upResp.Track

	up2 := httptest.NewRequest(http.MethodPost, "/api/tracks/upload", bytes.NewReader(wav2))
	up2.Header.Set("Authorization", "Bearer "+tok)
	up2.Header.Set("X-Filename", "two.wav")
	rec2 := httptest.NewRecorder()
	handler.ServeHTTP(rec2, up2)
	if rec2.Code != http.StatusCreated && rec2.Code != http.StatusOK {
		t.Fatalf("upload 2 failed: %d %s", rec2.Code, rec2.Body.String())
	}

	// Mark only track 1 as analyzed at the current version
	if err := store.UpsertTrackAnalysis(context.Background(), db.TrackAnalysis{
		TrackSHA256: t1.SHA256,
		RMSDB:       -18.0,
		PeakDB:      -1.0,
		GainDB:      2.0,
		Version:     player.AnalysisVersion,
	}); err != nil {
		t.Fatalf("UpsertTrackAnalysis: %v", err)
	}

	req := httptest.NewRequest(http.MethodGet, "/api/library/stats", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/library/stats failed: %d %s", rec.Code, rec.Body.String())
	}

	var stats struct {
		TotalTracks     int    `json:"total_tracks"`
		AnalyzedTracks  int    `json:"analyzed_tracks"`
		AnalysisVersion int    `json:"analysis_version"`
		AudioMode       string `json:"audio_mode"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &stats); err != nil {
		t.Fatalf("unmarshal stats: %v", err)
	}
	if stats.TotalTracks != 2 || stats.AnalyzedTracks != 1 || stats.AnalysisVersion != player.AnalysisVersion {
		t.Fatalf("unexpected stats: %+v", stats)
	}
}
