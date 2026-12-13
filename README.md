# DropDeck

DropDeck is a self-hosted, MPD-inspired remote audio player and shared music library. Play music locally on your device or stream/sync on demand to a lightweight Go backend connected to your speakers.

## Features

- **Local & Remote Playback**: Switch seamlessly between on-device playback and remote server audio hardware.
- **On-Demand Sync with 1-Track-Ahead Prefetch**: Tracks are hashed (SHA-256) and uploaded only when played or queued, prefetching one track ahead for smooth transitions.
- **Global 1:1 Deduplication**: Audio files are stored once on the server by SHA-256 hash with per-user uploader attribution.
- **WAV Local-Only Mode**: `.wav` files remain playable locally while excluded from remote syncing and remote library views.
- **Starred Songs & Dynamic Playlist**: Star your favorite tracks during playback (persisted locally and per-user on the server) and play them from the dynamic **Starred** playlist.
- **Gapless Playback & Hardware Mixer Control**: Supports gapless transitions and ALSA hardware mixer volume on Linux.
- **LAN Auto-Discovery**: Built-in UDP broadcast discovery finds DropDeck servers on your local network automatically.
- **Pure-Go, CGO-Free Backend**: Single static binary for `linux/amd64`, `linux/arm64` (Raspberry Pi), and `windows/amd64` with embedded SQLite (FTS5).

## Installation

### Backend (Linux / Raspberry Pi `systemd` Service)

Install or update the latest DropDeck backend release (`arm64` / `amd64`) with SHA-256 verification:

```bash
curl -fsSL https://raw.githubusercontent.com/dietmarflick/dropdeck/main/deploy/install-latest.sh | sudo bash
```

Optional environment variables:
- `DROPDECK_VERSION=v0.2.0` — pin a specific release tag (defaults to `latest`).
- Existing `/etc/dropdeck/dropdeck.env` configuration is preserved during updates.

### Client (Android APK)

1. Download `dropdeck.apk` from the latest [GitHub Release](https://github.com/dietmarflick/dropdeck/releases).
2. Install the APK on your Android device.
3. Open **DropDeck**, go to **Settings**, tap **Scan LAN** (or enter your server URL manually), and connect with your username and optional password.

## Documentation

- [Architecture & Sync Flow](docs/architecture.md) — System design, Mermaid diagrams, and storage layout.
- [Development & Operations](docs/development.md) — Building from source, cross-compilation, manual `systemd` setup, and CLI flags (`--help`, `--wipe-stale`, `--wipe-library`).
- [API Reference](docs/api.md) — REST endpoints and WebSocket (`/api/ws`) protocol.
- [Release Notes](docs/release-notes.md) — Changelog for DropDeck releases.
