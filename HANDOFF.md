# DropDeck Session Handoff

**Repository:** `https://github.com/dietmarflick/dropdeck` (Public, MIT [LICENSE](file:///home/droid/repos/dropdeck/LICENSE))  
**Latest Release:** `v0.1.0` (`dropdeck-linux-arm64`, `dropdeck-client.apk`, `SHA256SUMS.txt`)

---

## Current State

- **Foundations:** [README.md](file:///home/droid/repos/dropdeck/README.md), [AGENTS.md](file:///home/droid/repos/dropdeck/AGENTS.md), [LICENSE](file:///home/droid/repos/dropdeck/LICENSE), and [.gitignore](file:///home/droid/repos/dropdeck/.gitignore).
- **Go Backend (`/backend`):**
  - Pure Go (`CGO_ENABLED=0`) verified for `linux/amd64`, `linux/arm64`, and `windows/amd64`.
  - **Linux / Raspberry Pi Audio:** Implemented in [beep_backend_linux.go](file:///home/droid/repos/dropdeck/backend/internal/player/beep_backend_linux.go) using `github.com/ebitengine/purego` v0.11.3 (`dlopen("libasound.so.2")`) with `beep/v2` decoders (`FLAC`, `MP3`, `WAV`, `OGG`) and configurable `DROPDECK_ALSA_DEVICE` / `--alsa-device` ([config.go](file:///home/droid/repos/dropdeck/backend/internal/config/config.go)). Non-Linux targets use [beep_backend_speaker.go](file:///home/droid/repos/dropdeck/backend/internal/player/beep_backend_speaker.go), and headless testing uses [noop_backend.go](file:///home/droid/repos/dropdeck/backend/internal/player/noop_backend.go).
  - **Persistence & Search:** `modernc.org/sqlite` (WAL mode + `busy_timeout=5000`, `SetMaxOpenConns(1)`) with `tracks_fts` FTS5 triggers in [db.go](file:///home/droid/repos/dropdeck/backend/internal/db/db.go).
  - **Global Deduplication & Playlists:** SHA-256 pre-upload check/claim + 1:1 storage in [library.go](file:///home/droid/repos/dropdeck/backend/internal/library/library.go); per-user JSON playlists with startup index sync in [playlist.go](file:///home/droid/repos/dropdeck/backend/internal/playlist/playlist.go).
  - **API & Live Sync:** REST handlers in [server.go](file:///home/droid/repos/dropdeck/backend/internal/server/server.go) and WebSocket hub (`/api/ws`) in [hub.go](file:///home/droid/repos/dropdeck/backend/internal/ws/hub.go).
- **Auth & Session Persistence:**
  - SQLite `sessions` persistence (`CreateSession`, `GetSessionUsername`, `DeleteSession`, `DeleteSessionsForUser`) in [db.go](file:///home/droid/repos/dropdeck/backend/internal/db/db.go), `Logout`/`InvalidateUserSessions` in [auth.go](file:///home/droid/repos/dropdeck/backend/internal/auth/auth.go), and `POST /api/auth/logout` in [server.go](file:///home/droid/repos/dropdeck/backend/internal/server/server.go), verified in [auth_test.go](file:///home/droid/repos/dropdeck/backend/internal/auth/auth_test.go).
  - Flutter client persists the auth `token` in [settings_service.dart](file:///home/droid/repos/dropdeck/client/lib/core/settings_service.dart) and validates/reuses it on startup in [controller.dart](file:///home/droid/repos/dropdeck/client/lib/core/controller.dart).
- **Raspberry Pi Production Setup:**
  - `systemd` unit ([dropdeck.service](file:///home/droid/repos/dropdeck/deploy/systemd/dropdeck.service)), environment template ([dropdeck.env.example](file:///home/droid/repos/dropdeck/deploy/systemd/dropdeck.env.example)), and installer script ([install.sh](file:///home/droid/repos/dropdeck/deploy/systemd/install.sh)), documented in [README.md](file:///home/droid/repos/dropdeck/README.md).
- **Flutter Client (`/client`):**
  - Core models, `shared_preferences` settings, HTTP client (SHA-256 pre-check + streamed upload progress), and auto-reconnecting WebSocket client in [client/lib/core/](file:///home/droid/repos/dropdeck/client/lib/core/controller.dart).
  - Material 3 dark-first UI screens in `client/lib/features/` (`library`, `upload`, `playlists`, `player`, `settings`).
- **CI & Release Pipelines (`.github/workflows/`):**
  - [ci.yml](file:///home/droid/repos/dropdeck/.github/workflows/ci.yml): Runs Go `vet`, `test`, and cross-compilation (`linux/amd64`, `linux/arm64`, `windows/amd64`), plus Flutter `pub get`, `analyze --no-fatal-infos`, and `test`.
  - [release.yml](file:///home/droid/repos/dropdeck/.github/workflows/release.yml): Builds `dropdeck-linux-arm64` and `dropdeck-client.apk` (generates `client/android/` via `flutter create` if absent, enables `INTERNET` + `usesCleartextTraffic="true"` for LAN HTTP/WS, and ensures Android library plugins compile with at least SDK 36), and publishes GitHub Releases with `SHA256SUMS.txt` on `v*` tags.

---

## Verification Status

- **Backend:** `CGO_ENABLED=0 go test ./...` (`internal/auth`, `internal/player`, `internal/server`) and `CGO_ENABLED=0 go vet ./...` passing; cross-compiles cleanly.
- **CI & Release:** Both [ci.yml](file:///home/droid/repos/dropdeck/.github/workflows/ci.yml) and [release.yml](file:///home/droid/repos/dropdeck/.github/workflows/release.yml) passing (`v0.1.0` published).
- **End-to-End (Hardware + Mobile):** Verified `dropdeck-linux-arm64` running on Raspberry Pi (`:8877`, `audio=hardware`) with `dropdeck-client.apk` connected over LAN.

---

## Next Steps / Feature Planning

1. **Client Platform & Testing:**
   - Optionally commit `client/android/` (or desktop/iOS runners) for custom app icons, release keystore signing, and native configuration.
   - Add widget/client tests beyond [models_test.dart](file:///home/droid/repos/dropdeck/client/test/models_test.dart) (e.g., `ApiClient` and key UI flows).
2. **New Features:**
   - Ready to plan new features in the next session.
