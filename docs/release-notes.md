# Release Notes

## v0.3.1

### Fixes & Improvements
- **Album Grouping & `album_artist` Support**:
  - Backend (`library`, `db`): Extract `album_artist` metadata, auto-migrate `tracks.album_artist`, and unify `ListAlbums` and `Search` using a shared `groupAlbums` helper grouped by normalized `(album, album_artist)` with a `"Various Artists"` fallback for untagged compilations.
  - Client (`LocalTagReader`, `LocalLibraryService`): Parse ID3 `TP2`/`TPE2` and Vorbis `ALBUMARTIST`/`ALBUM ARTIST` tags, add `albumArtist` to track models, and group local albums by normalized `(album, albumArtist)` with case-insensitive artist deduplication.
- **Manual Playlist Track Reordering**: Added drag-and-drop track reordering (`ReorderableListView`) in the playlist detail view with optimistic UI updates, versioned request tracking, and error rollback persisted via `PUT /api/playlists/{id}`.

---

## v0.3.0

### Highlights
- **On-Demand Sync with 1-Track-Ahead Prefetch**: Replaced automatic bulk background syncing with on-demand syncing when playing or queuing tracks in Remote mode, prefetching only one upcoming track ahead for smooth transitions.
- **WAV Local-Only Mode**: `.wav` files remain playable locally on-device while excluded from remote syncing, Library Remote view, and the Remote tab (including tracks and albums).
- **Starred Songs & Dynamic Starred Playlist**: Star or unstar songs directly from the mini player or Now Playing screen. Stars are persisted locally and synced per-user on the backend via `GET /api/stars` and `PUT /api/stars/{sha256}`, with a dynamic **Starred** playlist in the Playlists tab.
- **Backend Play Tracking & Library Wipe CLI**:
  - Tracks record `last_played_at` whenever playback starts (including gapless advances).
  - Added `--wipe-stale` (removes tracks never played or not played in >30 days) and `--wipe-library` (removes all tracks, audio files, and cover cache) while preserving user accounts, sessions, and pruning removed tracks from playlists.
  - Added formatted `--help` CLI output with flags, environment variables, and examples.
- **Android Client Branding**: Renamed the Android app label to **DropDeck** and release APK artifact to `dropdeck.apk`.
- **Documentation**: Streamlined `README.md` and moved technical docs (`architecture.md`, `development.md`, `api.md`) with Mermaid diagrams into `docs/`.

---

## v0.2.0

- Added Linux ALSA hardware mixer volume control and UDP LAN auto-discovery (port `8877`).
- Added embedded cover art extraction and caching (`/api/tracks/{sha256}/cover`).
- Added local library discovery, Remote library view, and gapless playback support.
- Added Raspberry Pi `systemd` setup, one-line installer (`deploy/install-latest.sh`), persistent auth sessions, and DropDeck app icon.

---

## v0.1.0

- Initial release with pure-Go (`CGO_ENABLED=0`) backend, SQLite FTS5 library search, global SHA-256 deduplication, per-user playlists, WebSocket live state sync, and Flutter client.
