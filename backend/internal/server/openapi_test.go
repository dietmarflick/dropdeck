package server_test

import (
	"net/http"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"

	"github.com/dropdeck/backend/internal/server"
)

func TestOpenAPISpecAndSwaggerUI(t *testing.T) {
	handler, cleanup := newTestServer(t)
	defer cleanup()

	t.Run("GET /api/openapi.yaml serves valid public OpenAPI 3.0.3 spec", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/openapi.yaml", nil)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
		}
		if ct := rec.Header().Get("Content-Type"); !strings.Contains(ct, "application/yaml") {
			t.Fatalf("expected application/yaml Content-Type, got %q", ct)
		}

		spec := rec.Body.String()
		if strings.Contains(spec, "\t") {
			t.Fatal("openapi.yaml must not contain tab characters")
		}
		if !strings.Contains(spec, "openapi: 3.0.3") {
			t.Fatal("missing openapi: 3.0.3 header")
		}
		if !strings.Contains(spec, "version: "+server.ServerVersion) {
			t.Fatalf("expected spec info.version %s", server.ServerVersion)
		}

		expectedPaths := []string{
			"/api/health",
			"/api/openapi.yaml",
			"/api/docs",
			"/api/auth/login",
			"/api/auth/password",
			"/api/auth/logout",
			"/api/tracks/check",
			"/api/tracks/upload",
			"/api/tracks",
			"/api/tracks/most-played",
			"/api/tracks/{sha256}",
			"/api/tracks/metadata",
			"/api/tracks/delete",
			"/api/tracks/{sha256}/download",
			"/api/tracks/{sha256}/cover",
			"/api/tracks/{sha256}/lyrics",
			"/api/artists",
			"/api/albums",
			"/api/albums/delete",
			"/api/search",
			"/api/playlists",
			"/api/playlists/{id}",
			"/api/playlists/{id}/play",
			"/api/stars",
			"/api/stars/{sha256}",
			"/api/hidden",
			"/api/player/state",
			"/api/player/play",
			"/api/player/pause",
			"/api/player/resume",
			"/api/player/stop",
			"/api/player/next",
			"/api/player/previous",
			"/api/player/seek",
			"/api/player/volume",
			"/api/player/mode",
			"/api/player/queue",
			"/api/cd/state",
			"/api/cd/lookup",
			"/api/cd/reset",
			"/api/cd/cover",
			"/api/cd/play",
			"/api/cd/eject",
			"/api/cd/import",
			"/api/cd/import/cancel",
			"/api/cd/settings",
			"/api/radio/search",
			"/api/radio/countries",
			"/api/radio/favorites",
			"/api/radio/favorites/{uuid}",
			"/api/radio/play",
			"/api/radio/stations/{uuid}/favicon",
			"/api/ws",
		}
		for _, p := range expectedPaths {
			if !strings.Contains(spec, "\n  "+p+":\n") {
				t.Errorf("openapi.yaml missing path %s", p)
			}
		}

		// Verify every $ref under #/components/<kind>/<name> resolves in the spec.
		refPattern := regexp.MustCompile(`#/components/(schemas|parameters|responses)/([A-Za-z0-9_]+)`)
		for _, match := range refPattern.FindAllStringSubmatch(spec, -1) {
			kind, name := match[1], match[2]
			if !strings.Contains(spec, "\n    "+name+":\n") {
				t.Errorf("unresolved $ref #/components/%s/%s in openapi.yaml", kind, name)
			}
		}
	})

	t.Run("GET /api/docs and /api/docs/ serve Swagger UI without auth", func(t *testing.T) {
		for _, path := range []string{"/api/docs", "/api/docs/"} {
			req := httptest.NewRequest(http.MethodGet, path, nil)
			rec := httptest.NewRecorder()
			handler.ServeHTTP(rec, req)

			if rec.Code != http.StatusOK {
				t.Fatalf("%s: expected 200, got %d", path, rec.Code)
			}
			if ct := rec.Header().Get("Content-Type"); !strings.Contains(ct, "text/html") {
				t.Fatalf("%s: expected text/html Content-Type, got %q", path, ct)
			}
			body := rec.Body.String()
			if !strings.Contains(body, "SwaggerUIBundle") {
				t.Fatalf("%s: expected SwaggerUIBundle in HTML", path)
			}
			if !strings.Contains(body, "/api/openapi.yaml") {
				t.Fatalf("%s: expected /api/openapi.yaml reference in HTML", path)
			}
		}
	})

	t.Run("GET /api/docs/nonexistent falls through to protected /api/ middleware", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "/api/docs/nonexistent", nil)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)

		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("expected 401 for unauthenticated unknown sub-path, got %d", rec.Code)
		}
	})
}
