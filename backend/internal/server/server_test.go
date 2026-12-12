package server_test

import (
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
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
	libSvc, err := library.NewService(store, filepath.Join(dir, "tracks"))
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
