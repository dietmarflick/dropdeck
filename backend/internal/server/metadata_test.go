package server_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/dropdeck/backend/internal/db"
)

func TestTrackMetadataEndpoints(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	// Login as alice.
	loginBody, _ := json.Marshal(map[string]string{"username": "alice"})
	lReq := httptest.NewRequest(http.MethodPost, "/api/auth/login", bytes.NewReader(loginBody))
	lRec := httptest.NewRecorder()
	handler.ServeHTTP(lRec, lReq)
	if lRec.Code != http.StatusOK {
		t.Fatalf("login failed: %d %s", lRec.Code, lRec.Body.String())
	}
	var loginResp struct {
		Token string `json:"token"`
	}
	_ = json.Unmarshal(lRec.Body.Bytes(), &loginResp)
	tok := loginResp.Token

	// Upload a WAV track.
	wav := makeMinimalWAV()
	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload?filename=meta.wav", bytes.NewReader(wav))
	upReq.Header.Set("Authorization", "Bearer "+tok)
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d %s", upRec.Code, upRec.Body.String())
	}
	var upResp struct {
		Track db.Track `json:"track"`
	}
	_ = json.Unmarshal(upRec.Body.Bytes(), &upResp)
	oldSHA := upResp.Track.SHA256

	// Create a playlist containing oldSHA.
	plBody, _ := json.Marshal(map[string]any{"name": "My List", "track_sha256s": []string{oldSHA}})
	plReq := httptest.NewRequest(http.MethodPost, "/api/playlists", bytes.NewReader(plBody))
	plReq.Header.Set("Authorization", "Bearer "+tok)
	plRec := httptest.NewRecorder()
	handler.ServeHTTP(plRec, plReq)
	if plRec.Code != http.StatusCreated {
		t.Fatalf("create playlist failed: %d %s", plRec.Code, plRec.Body.String())
	}
	var plResp struct {
		ID string `json:"id"`
	}
	_ = json.Unmarshal(plRec.Body.Bytes(), &plResp)

	// PATCH metadata via go.senan.xyz/taglib (pure Go / Wasm).
	patchBody, _ := json.Marshal(map[string]string{
		"title":  "Retagged Song",
		"artist": "Retagged Artist",
		"album":  "Retagged Album",
	})
	pReq := httptest.NewRequest(http.MethodPatch, "/api/tracks/"+oldSHA, bytes.NewReader(patchBody))
	pReq.Header.Set("Authorization", "Bearer "+tok)
	pRec := httptest.NewRecorder()
	handler.ServeHTTP(pRec, pReq)
	if pRec.Code != http.StatusOK {
		t.Fatalf("PATCH /api/tracks/{sha} failed: %d %s", pRec.Code, pRec.Body.String())
	}
	var patchResp struct {
		OldSHA string   `json:"old_sha256"`
		NewSHA string   `json:"new_sha256"`
		Track  db.Track `json:"track"`
	}
	if err := json.Unmarshal(pRec.Body.Bytes(), &patchResp); err != nil {
		t.Fatalf("decode patch response: %v", err)
	}
	if patchResp.Track.Title != "Retagged Song" || patchResp.Track.Artist != "Retagged Artist" || patchResp.Track.Album != "Retagged Album" {
		t.Fatalf("unexpected patched track: %+v", patchResp.Track)
	}

	// Verify playlist updated if SHA changed.
	if patchResp.NewSHA != oldSHA {
		getPL := httptest.NewRequest(http.MethodGet, "/api/playlists/"+plResp.ID, nil)
		getPL.Header.Set("Authorization", "Bearer "+tok)
		plGetRec := httptest.NewRecorder()
		handler.ServeHTTP(plGetRec, getPL)
		if plGetRec.Code != http.StatusOK {
			t.Fatalf("get playlist failed: %d", plGetRec.Code)
		}
		var plDetail struct {
			TrackSHA256s []string `json:"track_sha256s"`
		}
		_ = json.Unmarshal(plGetRec.Body.Bytes(), &plDetail)
		if len(plDetail.TrackSHA256s) != 1 || plDetail.TrackSHA256s[0] != patchResp.NewSHA {
			t.Fatalf("expected playlist updated to %s, got %+v", patchResp.NewSHA, plDetail.TrackSHA256s)
		}
	}

	// Batch update album only.
	batchBody, _ := json.Marshal(map[string]any{
		"sha256s": []string{patchResp.NewSHA},
		"album":   "Batch Album",
	})
	bReq := httptest.NewRequest(http.MethodPost, "/api/tracks/metadata", bytes.NewReader(batchBody))
	bReq.Header.Set("Authorization", "Bearer "+tok)
	bRec := httptest.NewRecorder()
	handler.ServeHTTP(bRec, bReq)
	if bRec.Code != http.StatusOK {
		t.Fatalf("POST /api/tracks/metadata failed: %d %s", bRec.Code, bRec.Body.String())
	}
	var batchResp struct {
		Updated []db.Track `json:"updated"`
		Failed  []any      `json:"failed"`
	}
	_ = json.Unmarshal(bRec.Body.Bytes(), &batchResp)
	if len(batchResp.Updated) != 1 || len(batchResp.Failed) != 0 {
		t.Fatalf("unexpected batch result: %+v", batchResp)
	}
	if batchResp.Updated[0].Album != "Batch Album" || batchResp.Updated[0].Artist != "Retagged Artist" {
		t.Fatalf("expected only album updated, got %+v", batchResp.Updated[0])
	}
}
