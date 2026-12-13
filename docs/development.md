# Development & Operations

## Prerequisites

- **Backend**: Go 1.22+ (`CGO_ENABLED=0` supported for all targets).
  - On Linux runtime targets, `libasound2` (`libasound.so.2`) is required by `oto/v3` for hardware audio output (or run with `--noop-player` / `DROPDECK_NOOP_PLAYER=true` for headless environments).
- **Client**: Flutter 3.22+ / Dart 3.4+.

## Local Development Setup

### Backend

```bash
cd backend
go mod tidy
CGO_ENABLED=0 go run ./cmd/dropdeck --addr :8877 --data-dir ../data
```

### Flutter Client

```bash
cd client
flutter pub get
flutter run
```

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

## CLI Flags & Environment Variables

Run `dropdeck --help` to display all options and examples:

| Flag | Env Variable | Default | Description |
| :--- | :--- | :--- | :--- |
| `--addr` | `DROPDECK_ADDR` | `:8877` | HTTP listen address |
| `--data-dir` | `DROPDECK_DATA_DIR` | `./data` | Directory for DB, tracks, covers, and playlists |
| `--sample-rate` | `DROPDECK_SAMPLE_RATE` | `44100` | Audio output sample rate (Hz) |
| `--alsa-device` | `DROPDECK_ALSA_DEVICE` | `default` | ALSA playback device on Linux (e.g., `plughw:0,0`) |
| `--alsa-mixer` | `DROPDECK_ALSA_MIXER` | `""` | ALSA hardware mixer control name (auto-detected if empty) |
| `--discovery-port` | `DROPDECK_DISCOVERY_PORT` | `8877` | UDP port for LAN auto-discovery (`0` to disable) |
| `--noop-player` | `DROPDECK_NOOP_PLAYER` | `false` | Use headless `NoopPlayer` instead of audio hardware |
| `--wipe-stale` | — | `false` | Wipe tracks never played or not played for >30 days, then exit |
| `--wipe-library` | — | `false` | Wipe all tracks, audio files, and cover cache, then exit |
| `--help` / `-h` | — | — | Print CLI usage, environment variables, and examples |

> **Note**: Both `--wipe-stale` and `--wipe-library` preserve user accounts and sessions, delete matching audio/cover files from disk, and prune removed tracks from user playlists.

## Manual `systemd` Setup (Raspberry Pi / Debian)

1. Copy the `dropdeck-linux-arm64` binary to your host.
2. Run the install script as root:
   ```bash
   sudo ./deploy/systemd/install.sh /path/to/dropdeck-linux-arm64
   ```
   This creates a `dropdeck` system user (in the `audio` group), initializes `/var/lib/dropdeck`, installs `/etc/dropdeck/dropdeck.env`, and enables `dropdeck.service`.
3. Customize `/etc/dropdeck/dropdeck.env` if needed (for example, set `DROPDECK_ALSA_DEVICE` using `aplay -l`), then restart:
   ```bash
   sudo systemctl restart dropdeck
   sudo journalctl -u dropdeck -f
   ```

## Running Tests & Linters

```bash
# Backend
cd backend
CGO_ENABLED=0 go vet ./...
CGO_ENABLED=0 go test ./...

# Client
cd client
flutter analyze
flutter test
```
