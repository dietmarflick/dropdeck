# DropDeck Session Handoff

**Target Deployment Goal:** Run the DropDeck Go backend on a **Raspberry Pi (`linux/arm64`)** outputting audio through a **HiFiBerry DAC**, controlled remotely by the Flutter client.

---

## Current State
- **Repository:** `/home/droid/repos/dropdeck` (`main` pushed to `https://github.com/dietmarflick/dropdeck.git`, commit `8268d4f`).
- **Foundations:** [README.md](file:///home/droid/repos/dropdeck/README.md), [AGENTS.md](file:///home/droid/repos/dropdeck/AGENTS.md), and [.gitignore](file:///home/droid/repos/dropdeck/.gitignore).
- **Go Backend (`/backend`):**
  - Pure Go (`CGO_ENABLED=0`) verified for `linux/amd64`, `linux/arm64`, and `windows/amd64`.
  - **Linux / Raspberry Pi Audio:** `oto/v3` requires CGO on Linux, so Linux playback is implemented in [beep_backend_linux.go](file:///home/droid/repos/dropdeck/backend/internal/player/beep_backend_linux.go) using `github.com/ebitengine/purego` (`dlopen("libasound.so.2")`) with `beep/v2` decoders (`FLAC`, `MP3`, `WAV`, `OGG`). Non-Linux targets use [beep_backend_speaker.go](file:///home/droid/repos/dropdeck/backend/internal/player/beep_backend_speaker.go), and headless testing uses [noop_backend.go](file:///home/droid/repos/dropdeck/backend/internal/player/noop_backend.go).
  - **Persistence & Search:** `modernc.org/sqlite` (WAL mode + `busy_timeout=5000`, `SetMaxOpenConns(1)`) with `tracks_fts` FTS5 triggers in [db.go](file:///home/droid/repos/dropdeck/backend/internal/db/db.go).
  - **Global Deduplication & Playlists:** SHA-256 pre-upload check/claim + 1:1 storage in [library.go](file:///home/droid/repos/dropdeck/backend/internal/library/library.go); per-user JSON playlists synced to SQLite in [playlist.go](file:///home/droid/repos/dropdeck/backend/internal/playlist/playlist.go).
  - **API & Live Sync:** REST handlers in [server.go](file:///home/droid/repos/dropdeck/backend/internal/server/server.go) and WebSocket hub (`/api/ws`) in [hub.go](file:///home/droid/repos/dropdeck/backend/internal/ws/hub.go).
- **Flutter Client (`/client`):**
  - Core models, settings (`shared_preferences`), HTTP client (SHA-256 pre-check + streamed upload progress), and WebSocket client in [client/lib/core/](file:///home/droid/repos/dropdeck/client/lib/core/controller.dart).
  - Material 3 dark-first UI screens in `client/lib/features/` (`library`, `upload`, `playlists`, `player`, `settings`).

---

## Verification Status
- **Backend (verified):**
  - `CGO_ENABLED=0 go test -v ./...` passed (`TestManagerQueueAndControls`, `TestEndToEndUploadDedupSearchPlaylistAndPlay`).
  - `CGO_ENABLED=0 go vet ./...` passed.
  - `CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build ./cmd/dropdeck` succeeded.
  - `CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build ./cmd/dropdeck` succeeded.
  - `CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build ./cmd/dropdeck` succeeded.
- **Flutter Client (not yet verified):**
  - `flutter` CLI was not installed in the previous environment, so `flutter pub get`, `flutter analyze`, and `flutter test` have not been run yet.

---

## Next Steps (Raspberry Pi + HiFiBerry DAC + Client)

### 1. Deploy & Test Backend on Raspberry Pi (`linux/arm64`)
1. **Cross-compile the ARM64 binary:**
   ```bash
   cd backend
   CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o bin/dropdeck-linux-arm64 ./cmd/dropdeck
   ```
2. **Verify HiFiBerry ALSA configuration on the Pi:**
   - Ensure `libasound2` is installed (`sudo apt-get install -y libasound2`).
   - Confirm the HiFiBerry overlay is active in `/boot/firmware/config.txt` (e.g., `dtoverlay=hifiberry-dacplus` and `dtparam=audio=off`) and visible via `aplay -l`.
   - Ensure `/etc/asound.conf` routes ALSA `default` through `plughw` to the HiFiBerry card (e.g., `pcm.!default { type plug slave.pcm "hw:0,0" }`) so `beep_backend_linux.go` (which opens `"default"` at `S16_LE` stereo) converts cleanly if the DAC expects `S24_LE`/`S32_LE`.
   - *(Optional enhancement)* Make the ALSA device name configurable via `DROPDECK_ALSA_DEVICE` / `--alsa-device` (defaulting to `"default"`) in [config.go](file:///home/droid/repos/dropdeck/backend/internal/config/config.go) and [beep_backend_linux.go](file:///home/droid/repos/dropdeck/backend/internal/player/beep_backend_linux.go).
3. **Test audio playback on the Pi:**
   - Run `./dropdeck-linux-arm64 --addr :8080 --data-dir ./data`.
   - Verify FLAC, MP3, WAV, and OGG playback, seeking, and volume control through the HiFiBerry DAC.
   - Set up a `systemd` unit on the Pi for always-on background operation.

### 2. Verify & Polish Flutter Client (`/client`)
1. Run `flutter create .` (for target platforms), `flutter pub get`, and `flutter analyze` in `/client`.
2. Add unit/widget tests for `ApiClient`, `PlayerState.fromJson`, and key UI flows.
3. Point the Flutter app's Settings screen at `http://<raspberry-pi-ip>:8080` and verify:
   - Passwordless & password-protected login
   - Multi-file upload + instant SHA-256 deduplication across multiple users
   - Live WebSocket state sync across connected clients

### 3. Optional Hardening
- Persist auth tokens in SQLite (or use HMAC-signed tokens) so client sessions survive Pi reboots without re-login.
- Add a startup playlist index sync in [playlist.go](file:///home/droid/repos/dropdeck/backend/internal/playlist/playlist.go) for any JSON playlists already in `./data/users/<username>/playlists/`.
- Add WebSocket auto-reconnect with backoff in [ws_client.dart](file:///home/droid/repos/dropdeck/client/lib/core/ws_client.dart).
