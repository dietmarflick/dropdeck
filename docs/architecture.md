# DropDeck Architecture

## System Overview

```mermaid
flowchart LR
    Client["Flutter Client (DropDeck)"]
    Backend["Go Backend Server (net/http + WebSocket)"]
    DB["SQLite + FTS5 (modernc.org/sqlite)"]
    Tracks["Global Audio Store (data/tracks/sha256.ext)"]
    Playlists["Per-User Playlists (data/users/user/playlists/*.json)"]
    Audio["Audio Hardware (beep/v2 + oto/v3: ALSA / CoreAudio / WinMM)"]

    Client <-->|"REST API + /api/ws + UDP Discovery"| Backend
    Backend --> DB
    Backend --> Tracks
    Backend --> Playlists
    Backend --> Audio
```

## On-Demand Sync & 1-Track-Ahead Prefetch

When playing a local list or album in **Remote** mode, DropDeck avoids bulk-uploading the entire library. It syncs only the requested track and prefetches **one track ahead** as playback advances:

```mermaid
sequenceDiagram
    participant Client as Flutter Client
    participant Sync as BackgroundSyncService
    participant Server as DropDeck Backend
    participant Player as Backend Audio Player

    Client->>Sync: ensureSynced(track[i])
    Sync->>Server: POST /api/tracks/check (SHA-256)
    alt Missing on server
        Sync->>Server: POST /api/tracks/upload (1:1 stream)
    end
    Sync-->>Client: Remote Track[i]
    Client->>Server: POST /api/player/queue (replace with Track[i])
    Server->>Player: Start Track[i]

    Note over Client,Sync: Prefetch only 1 track ahead
    Client->>Sync: prefetchTrack(track[i+1])
    Sync->>Server: Check / Upload Track[i+1]
    Sync-->>Client: Remote Track[i+1]
    Client->>Server: POST /api/player/queue (add Track[i+1])

    Player-->>Server: Track[i] finishes -> starts Track[i+1]
    Server-->>Client: WS /api/ws (currentTrack = Track[i+1])
    Client->>Sync: prefetchTrack(track[i+2])
```

## Storage Layout & Deduplication

All data lives under `--data-dir` (default `./data`):

- `dropdeck.db`: SQLite database (WAL mode, `busy_timeout=5000`) storing users, sessions, track metadata, FTS5 search index (`tracks_fts`), `track_uploaders`, `user_stars`, and playlist index.
- `tracks/<sha256>.<ext>`: Global, deduplicated 1:1 copy of each uploaded audio file. Multiple users uploading the same file share a single audio file on disk and are recorded in `track_uploaders`.
- `covers/<sha256>.<jpg|png|webp|none>`: Cached embedded cover art extracted from audio tags.
- `users/<username>/playlists/<id>.json`: Per-user playlist files synced with the SQLite `playlists` index.
