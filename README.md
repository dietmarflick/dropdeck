# DropDeck

DropDeck is a self-hosted, MPD-inspired remote audio player and shared music library. Play music locally on your device, control a lightweight Go backend connected to your speakers (via the Android app or the built-in Web UI), sync libraries directly between servers, and play across multiple rooms.

## Features

- **Local, Remote & Built-In Web Playback**: Switch seamlessly between on-device playback and remote server audio hardware, or open the embedded Web UI directly from your DropDeck server.
- **Multi-Server Profiles & Playback Transfer**: Save multiple DropDeck servers, discover LAN instances automatically (UDP broadcast), and transfer your active queue, playback mode, EQ settings, and exact playback position when switching servers.
- **Server-to-Server Sync with Tombstones**: Pull tracks, cover art, playlists, starred tracks, hidden items, co-uploader attribution, and optional radio favorites / analysis data directly between servers. Deletions are recorded indefinitely as tombstones so deleted tracks never re-sync back (defaults to soft-delete / hide on target).
- **Multi-Room Synced Playback**: Toggle **Play on both (multi-room sync)** in Settings (or choose **Play on Both** when switching servers) to play across multiple servers with clock-offset compensation, scheduled drift correction, and automatic track-change syncing.
- **On-Demand Sync & Offline Downloads**: Tracks are hashed (SHA-256) and uploaded on demand with 1-track-ahead prefetch, stored once globally with per-user attribution, and downloadable back to your device for offline listening.
- **Audio Optimize DSP & 5-Band Parametric EQ**: Pure-Go whole-track loudness/EQ analysis persisted in SQLite, real-time mastering with presets (`auto`, `rock`, `bass`, `vocal`, `jazz`, `flat`, `custom`) and 4 custom sliders, plus a bit-perfect **Off** mode.
- **Hi-Res Linux ALSA & Gapless Playback**: Supports gapless transitions, ALSA hardware mixer volume control, bit-exact playback on Linux, and automatically releases the ALSA PCM device when idle or stopped.
- **Audio CD, Internet Radio & Lyrics**: Play and rip optical Audio CDs (with MusicBrainz lookup and cover art), search/favourite/play Internet Radio stations with live ICY titles, and display cached synced lyrics via `lrclib.net`.
- **Library Management**: Full-text search (SQLite FTS5), artist view with latest-track cover art, dynamic **Starred** playlist, per-user rule-based hiding (tracks, albums, artists), and CGO-free embedded tag editing (single or batch).
- **Pure-Go, CGO-Free Backend**: Single static binary for `linux/amd64`, `linux/arm64` (Raspberry Pi 3/4/5), `linux/armv7` (Raspberry Pi 2), and `windows/amd64` with embedded SQLite and an OpenAPI 3.0.3 spec / Swagger UI at `/api/docs`.

## Installation

### Backend (Linux / Raspberry Pi `systemd` Service)

Install or update the latest DropDeck backend release (`arm64` / `armv7` / `amd64`) with SHA-256 verification:

```bash
curl -fsSL https://raw.githubusercontent.com/dietmarflick/dropdeck/main/deploy/install-latest.sh | sudo bash
```

Optional environment variables:
- `DROPDECK_VERSION=v0.16.2` — pin a specific release tag (defaults to `latest`).
- Existing `/etc/dropdeck/dropdeck.env` configuration is preserved during updates.

### Client (Web UI & Android APK)

- **Web UI**: Open `http://<server-host>:8877` in any browser and sign in.
- **Android APK**:
  1. Download `dropdeck.apk` from the latest [GitHub Release](https://github.com/dietmarflick/dropdeck/releases).
  2. Install the APK on your Android device.
  3. Open **DropDeck**, go to **Settings**, tap **Scan LAN** (or **Add Server**), and connect with your username and optional password.

## Documentation

- [Architecture & Sync Flow](docs/architecture.md) — System design, Mermaid diagrams, and storage layout.
- [Development & Operations](docs/development.md) — Building from source, cross-compilation, manual `systemd` setup, and CLI flags (`--help`, `--wipe-stale`, `--wipe-library`).
- [API Reference](docs/api.md) — REST endpoints and WebSocket (`/api/ws`) protocol (interactive Swagger UI available at `/api/docs` on a running server).
- [Release Notes](docs/release-notes.md) — Changelog for DropDeck releases.
