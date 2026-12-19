package server_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/dropdeck/backend/internal/db"
)

func TestHiddenEndpoints(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	login := func(username string) string {
		t.Helper()
		body, _ := json.Marshal(map[string]string{"username": username})
		req := httptest.NewRequest(http.MethodPost, "/api/auth/login", bytes.NewReader(body))
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("login %s failed: %d %s", username, rec.Code, rec.Body.String())
		}
		var resp struct {
			Token string `json:"token"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode login: %v", err)
		}
		return resp.Token
	}

	aliceTok := login("alice")
	bobTok := login("bob")

	// Upload a track as alice.
	wav := makeMinimalWAV()
	upReq := httptest.NewRequest(http.MethodPost, "/api/tracks/upload?filename=test.wav", bytes.NewReader(wav))
	upReq.Header.Set("Authorization", "Bearer "+aliceTok)
	upRec := httptest.NewRecorder()
	handler.ServeHTTP(upRec, upReq)
	if upRec.Code != http.StatusCreated {
		t.Fatalf("upload failed: %d %s", upRec.Code, upRec.Body.String())
	}
	var upResp struct {
		Track db.Track `json:"track"`
	}
	if err := json.Unmarshal(upRec.Body.Bytes(), &upResp); err != nil {
		t.Fatalf("decode upload: %v", err)
	}
	sha := upResp.Track.SHA256

	// Hide track for alice.
	hideBody, _ := json.Marshal(map[string]string{"kind": "track", "sha256": sha})
	putReq := httptest.NewRequest(http.MethodPut, "/api/hidden", bytes.NewReader(hideBody))
	putReq.Header.Set("Authorization", "Bearer "+aliceTok)
	putRec := httptest.NewRecorder()
	handler.ServeHTTP(putRec, putReq)
	if putRec.Code != http.StatusOK {
		t.Fatalf("PUT /api/hidden failed: %d %s", putRec.Code, putRec.Body.String())
	}

	// GET /api/tracks hides it by default for alice, shows with include_hidden=true.
	countTracks := func(tok, path string) int {
		t.Helper()
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("GET %s failed: %d %s", path, rec.Code, rec.Body.String())
		}
		var resp struct {
			Tracks []db.Track `json:"tracks"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode tracks: %v", err)
		}
		return len(resp.Tracks)
	}

	if got := countTracks(aliceTok, "/api/tracks"); got != 0 {
		t.Fatalf("expected 0 tracks for alice, got %d", got)
	}
	if got := countTracks(aliceTok, "/api/tracks?include_hidden=true"); got != 1 {
		t.Fatalf("expected 1 track for alice with include_hidden=true, got %d", got)
	}
	if got := countTracks(bobTok, "/api/tracks"); got != 1 {
		t.Fatalf("expected 1 track for bob, got %d", got)
	}

	// GET /api/hidden lists the rule for alice.
	listReq := httptest.NewRequest(http.MethodGet, "/api/hidden", nil)
	listReq.Header.Set("Authorization", "Bearer "+aliceTok)
	listRec := httptest.NewRecorder()
	handler.ServeHTTP(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("GET /api/hidden failed: %d %s", listRec.Code, listRec.Body.String())
	}
	var listResp struct {
		Items []db.HiddenItem `json:"items"`
	}
	if err := json.Unmarshal(listRec.Body.Bytes(), &listResp); err != nil {
		t.Fatalf("decode hidden list: %v", err)
	}
	if len(listResp.Items) != 1 || listResp.Items[0].SHA256 != sha {
		t.Fatalf("unexpected hidden list: %+v", listResp.Items)
	}

	// DELETE /api/hidden via query params restores visibility.
	delReq := httptest.NewRequest(http.MethodDelete, "/api/hidden?kind=track&sha256="+sha, nil)
	delReq.Header.Set("Authorization", "Bearer "+aliceTok)
	delRec := httptest.NewRecorder()
	handler.ServeHTTP(delRec, delReq)
	if delRec.Code != http.StatusOK {
		t.Fatalf("DELETE /api/hidden failed: %d %s", delRec.Code, delRec.Body.String())
	}
	if got := countTracks(aliceTok, "/api/tracks"); got != 1 {
		t.Fatalf("expected 1 track for alice after delete, got %d", got)
	}
}
