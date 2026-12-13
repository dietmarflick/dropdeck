# DropDeck

DropDeck is a self-hosted, MPD-inspired remote audio player and shared music uploader. Clients discover local audio files, deduplicate and upload them 1:1 to a global shared library on the server, and control playback directly on the backend's audio hardware.

## Architecture

```text
+-----------------------+       REST API + WebSocket       +----------------------------------+
|   Flutter Client      | <------------------------------> |        Go Backend Server         |
| (Android/Linux/Win/   |   SHA-256 check, 1:1 upload,     |  - net/http REST + /api/ws       |
|  iOS)                 |   library browse, player ctrl    |  - modernc.org/sqlite (FTS5)     |
+-----------------------+                                  |  - beep/v2 + oto/v3 (pure Go)    |
                                                           |  - ./data/tracks/<sha256>.<ext>  |
                                                           |  - ./data/users/<user>/playlists |
                                                           +----------------+-----------------+
                                                                            |
                                                                            v
                                                                 Server Audio Hardware
                                                               (ALSA / CoreAudio / WinMM)
```

## Prerequisites

- **Backend:** Go 1.22+ (`CGO_ENABLED=0` supported for all targets).
  - On Linux runtime targets, `libasound2` (`libasound.so.2`) is required by `oto/v3` for audio output (or run with `--noop-player` / `DROPDECK_NOOP_PLAYER=true` for headless testing).
- **Client:** Flutter 3.22+ / Dart 3.4+.

## Local Development Setup

### 1. Run the Backend
```bash
cd backend
go mod tidy
CGO_ENABLED=0 go run ./cmd/dropdeck --addr :8080 --data-dir ../data
```

Environment variables (override flags):
- `DROPDECK_ADDR` (default `:8080`)
- `DROPDECK_DATA_DIR` (default `./data`)
- `DROPDECK_SAMPLE_RATE` (default `44100`)
- `DROPDECK_ALSA_DEVICE` (default `default`, Linux ALSA playback device)
- `DROPDECK_NOOP_PLAYER` (default `false`)

### 2. Run the Flutter Client
```bash
cd client
flutter pub get
flutter run
```

In the app's **Settings** tab, enter your backend URL (e.g., `http://192.168.1.50:8080`), a username, and an optional password.

## Cross-Compilation (Pure Go, CGO-Free)

```bash
cd backend

# Linux x86_64
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -o bin/dropdeck-linux-amd64 ./cmd/dropdeck

# Linux ARM64 (e.g., Raspberry Pi)
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o bin/dropdeck-linux-arm64 ./cmd/dropdeck

# Windows x86_64
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -o bin/dropdeck-windows-amd64.exe ./cmd/dropdeck
```

## Raspberry Pi Production Setup (`systemd`)

For always-on startup on a Raspberry Pi (or any Debian/systemd Linux host), use the unit file and installer in `deploy/systemd/`:

1. Copy the `dropdeck-linux-arm64` binary (built above or downloaded from GitHub Releases) to your Pi.
2. Run the install script as root:
   ```bash
   sudo ./deploy/systemd/install.sh /path/to/dropdeck-linux-arm64
   ```
   This creates a `dropdeck` system user (added to the `audio` group), initializes `/var/lib/dropdeck`, installs `/etc/dropdeck/dropdeck.env` from `deploy/systemd/dropdeck.env.example`, and enables `dropdeck.service`.
3. Customize `/etc/dropdeck/dropdeck.env` if needed (for example, set `DROPDECK_ALSA_DEVICE` using `aplay -l`, or change `DROPDECK_ADDR`), then restart:
   ```bash
   sudo systemctl restart dropdeck
   sudo journalctl -u dropdeck -f
   ```

## API Quick Reference

Authentication: `Authorization: Bearer <token>` (from `/api/auth/login`) or `Authorization: Basic <base64>`.

| Area | Endpoints |
| :--- | :--- |
| **Auth & Health** | `GET /api/health`, `POST /api/auth/login`, `POST /api/auth/logout`, `POST /api/auth/password` |
| **Upload & Dedup** | `POST /api/tracks/check`, `POST /api/tracks/upload` |
| **Library & Search** | `GET /api/search`, `GET /api/tracks`, `GET /api/artists`, `GET /api/albums` |
| **Playlists** | `GET /api/playlists`, `POST /api/playlists`, `GET/PUT/DELETE /api/playlists/{id}`, `POST /api/playlists/{id}/play` |
| **Playback** | `GET /api/player/state`, `POST /api/player/{play,pause,resume,stop,next,previous,seek,volume,mode,queue}` |
| **Live Sync** | `GET /api/ws?token=...` (WebSocket) |
