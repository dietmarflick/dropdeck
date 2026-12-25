# Release Notes

## v0.17.3

### Fixes & Improvements
- **Favourite Radio as a Single Playlist Entry**:
  - Replaced the inline expanded **Favourite Radio** section on `PlaylistsScreen` (`client/lib/features/playlists/playlists_screen.dart`) with a single dynamic playlist entry (`Dynamic • N station(s)`) alongside **Starred**, **New added**, and **Most played**, with a trailing play button (disabled when empty).
  - Added `_FavouriteRadioDetailPage` matching the other playlist detail pages with a **Search Radio** action, **Play All** button, empty state with search shortcut, live favourite removal, station favicon cover art, current-station highlight, and persistent `MiniPlayerBar`.
  - Updated and expanded widget tests in `client/test/playlists_screen_test.dart` to cover the collapsed entry, detail navigation, playback queuing, live removal count updates, and empty state.

---

## v0.17.2

### Fixes & Improvements
- **Client Update Check on Startup**:
  - Added `UpdateService` (`client/lib/core/update_service.dart`) to check GitHub Releases (`dietmarflick/dropdeck`) on client startup using SemVer comparison, skipping silently when `APP_VERSION` is unset or on network/parsing errors.
  - Added `UpdateAvailableDialog` (`client/lib/widgets/update_available_dialog.dart`) displaying the current and latest version, a clickable link that opens the release in the browser via `url_launcher`, collapsed-by-default release notes (`ExpansionTile`), and a session-only **Later** button.
  - Wired the startup check into `HomeShell` (`client/lib/app.dart`), deferring the dialog on Web until initialization/login completes.
  - Updated `.github/workflows/release.yml` to inject `--dart-define=APP_VERSION=...` into both Web and Android release builds and add Android 11+ `<queries>` intent for `https` links.
  - Added unit and widget tests in `client/test/update_service_test.dart`.

---

## v0.17.1

### Fixes & Improvements
- **Cover Art in All Playlists**:
  - Added a shared `_buildPlaylistTrackCover` helper in `client/lib/features/playlists/playlists_screen.dart` so track rows in **Starred**, **New added**, **Most played**, and user server playlists display cover art (`CoverArtWidget.local` with remote fallback, or `CoverArtWidget.remote`).
  - Added a play-icon scrim overlay and highlighted title styling for the currently playing track while preserving the `'Play from here'` tap target and tooltip.
  - Extended widget tests in `client/test/playlists_screen_test.dart` to verify cover art renders in both dynamic and user playlists.

---

## v0.17.0

### Highlights
- **New Dynamic Playlists ("New added" & "Most played")**:
  - Added two new connected-only dynamic playlists beneath **Starred** in **My Playlists** (`client/lib/features/playlists/playlists_screen.dart`), each capped at **50 tracks**.
  - **New added** lists the 50 most recently uploaded tracks via `GET /api/tracks?sort=uploaded_at&order=desc&limit=50`, respecting per-user hidden items.
  - **Most played** ranks the authenticated user's played tracks by play count descending (tie-broken by `last_played_at` and title), displaying per-track play counts and excluding unplayed and hidden tracks.
  - Refactored `_StarredPlaylistDetailPage` into a reusable `_DynamicPlaylistDetailPage` shared by **Starred**, **New added**, and **Most played**.
- **Per-User Play Count Tracking**:
  - Added a `user_play_counts` SQLite table (`backend/internal/db/db.go`) with `RecordUserTrackPlay` and `ListMostPlayedTracks` while keeping `tracks.last_played_at` intact for `WipeStaleTracks`.
  - Added `play_count` preservation on metadata edits in `RekeyAndUpdateTrack` and added indexes `idx_tracks_uploaded_at` and `idx_user_play_counts_user_rank`.
  - Added `activeUser` tracking and `SetActiveUser` on `player.Manager` (`backend/internal/player/manager.go`) so both direct playback and gapless/auto-advanced transitions attribute plays to the user who initiated playback.
  - Added `GET /api/tracks/most-played` (`backend/internal/server/server.go`), updated `backend/internal/openapi/openapi.yaml` (including `Track.play_count`), and added unit, HTTP, and widget tests.

---

## v0.16.2

### Fixes & Improvements
- **Multi-Room "Play on Both" Pairing on Server Switch**:
  - Updated `switchAndTransferPlayback` (`client/lib/core/controller.dart`) to keep the previous server's token alive (`logoutSource: false`) when choosing **Play on Both** and immediately pair/enable multi-room on the new active server pointing back to the previous server so next, previous, pause, stop, and seek control both instances.
  - Extended `POST /api/sync/multiroom` (`backend/internal/server/sync.go`, `backend/internal/sync/service.go`, `client/lib/core/api_client.dart`) with optional `peer_name`, `peer_url`, and `peer_token` fields for one-shot pairing & enable.
- **Stop / Pause Ordering in Multi-Room Sync**:
  - Added a monotonically increasing `Seq` field on `RemoteCommand` (`backend/internal/sync/service.go`) so delayed in-flight heartbeats can never restart a follower after a newer `stop` or `pause` command.
  - Emitted `pause`/`resume` commands for radio tracks in `backend/internal/player/manager.go`.
  - Extended `TestMultiRoomNextAndHeartbeatSelfHeal` to assert stale heartbeats are ignored after `stop`.
- **Artist View Images**:
  - Parsed `uploaded_at` on `Track` (`client/lib/core/models.dart`) and updated `_buildArtistsList` (`client/lib/features/library/library_screen.dart`) to display the cover art of each artist's latest song inside a circular avatar (falling back to `Icons.person`).

---

## v0.16.1

### Fixes & Improvements
- **Multi-Room Track Switching & Playback Delay**:
  - Emitted missing multi-room commands in `Manager.Next()`, `onTrackFinished()`, `onGaplessAdvanced()`, and `Previous()` (when restarting past 3s) in `backend/internal/player/manager.go` so switching tracks and auto-advancing stay in sync on follower servers.
  - Updated `heartbeat` in `backend/internal/sync/service.go` to carry the full queue/index and self-heal if a follower is stopped or on a different track.
  - Removed the artificial 700ms follower start delay in favor of immediate elapsed-time start with post-load seek compensation, applied `clockOffsets` to `LeaderTimeMs` on commands and heartbeats, and guarded drift streak state with `s.mu`.
  - Added `TestMultiRoomNextAndHeartbeatSelfHeal` in `backend/internal/sync/service_test.go`.
- **Co-Uploader Attribution Sync**:
  - Added `syncTrackUploaders` in `backend/internal/sync/service.go` to preserve additional claimants from `track_uploaders` for users that exist on the target server (both newly downloaded and skipped existing tracks).
- **Saved Server Card Layout (Mobile)**:
  - Moved the **Sync** and **Connect** buttons onto their own right-aligned row below the `ListTile` in `client/lib/features/settings/settings_screen.dart` and added single-line ellipsis truncation so server names and URLs get the full card width.

---

## v0.16.0

### Highlights
- **Server-to-Server Sync & Deletion Tombstones**:
  - Added pure-Go pull sync (`backend/internal/sync/service.go`) allowing the active server to sync tracks, cover art, playlists, starred tracks, hidden items, and optional radio favorites / audio analysis cache directly to another DropDeck instance without duplicating files.
  - Added `sync_peers` and `sync_tombstones` SQLite tables (`backend/internal/db/db.go`, `backend/internal/db/sync.go`) to track paired servers and record deletions indefinitely so deleted items are never re-synced back; re-uploading or re-adding clears the matching tombstone.
  - Supports three deletion policies for tracks hard-deleted on the source server: **Hide on target (soft delete, default)**, **Skip only**, and **Hard delete on target (mirror)**.
  - Added `/api/sync/{clock,manifest,peers,peers/{id},pull,cancel}` endpoints (`backend/internal/server/sync.go`), OpenAPI documentation, and real-time `sync_state` WebSocket updates.
- **Multi-Room Synced Playback (Leader–Follower)**:
  - Added `/api/sync/multiroom` and `/api/sync/multiroom/command` with NTP-style `/api/sync/clock` offset estimation, scheduled `play_at_ms` start, 2-second heartbeats, and `250ms` drift correction with 2-heartbeat confirmation.
  - Added `ServerTimeMs`, `LoadQueueAt`, and `SetOnCommand` hooks in `backend/internal/player/manager.go` and real-time `multiroom_state` WebSocket updates.
  - Added a **Sync** button, live progress bar, **Synced** badge, and **Play on both (multi-room sync)** toggle to saved server tiles in **Settings** (`client/lib/features/settings/settings_screen.dart`), plus `SyncOptionsDialog`.
- **Cross-Server Playback Transfer (Handoff)**:
  - Added `POST /api/player/transfer` to transfer queue, playback modes, EQ settings, and exact playback position to another server, skipping any unsynced tracks gracefully.
  - Added `TransferPlaybackDialog` when switching servers in **Settings** while a track is playing or paused, with **Transfer & Resume**, **Play on Both**, **Switch Only**, and **Cancel** options.

---

## v0.15.4

### Fixes & Improvements
- **Raspberry Pi 2 (`linux/armv7`) Release Support**:
  - Extended `.github/workflows/release.yml` to build, upload, checksum, and publish `dropdeck-linux-armv7` (`CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7`).
  - Fixed a 32-bit ALSA FFI ABI mismatch in `backend/internal/player/beep_backend_linux.go` by changing `sndPCMWritei` from `uint64`/`int64` to `uint`/`int` to match C `snd_pcm_uframes_t` / `snd_pcm_sframes_t` (`unsigned long` / `long`) on both 32-bit and 64-bit Linux.
  - Updated `deploy/install-latest.sh` to map `armv7l`/`armv7` to `dropdeck-linux-armv7` automatically.
  - Updated `deploy/systemd/install.sh` to auto-detect `arm64`, `armv7`, and `amd64` via `uname -m` when no binary path argument is passed.

---

## v0.15.3

### Fixes & Improvements
- **5-Band Parametric Equalizer Modal with Presets & Custom Sliders**:
  - Upgraded `MasteringStreamer` (`backend/internal/player/dsp.go`) to a 5-band parametric EQ (28 Hz sub-rumble HPF + 95 Hz Bass, 350 Hz Low-Mid, 3.2 kHz Presence, 9.5 kHz Air) with music-style presets (`auto`, `rock`, `bass`, `vocal`, `jazz`, `flat`, `custom`) and stronger rich `auto` voicing (`normMinGain` capped at `-2 dB` / static dip capped at `-1.5 dB` so loud CDs never feel quieter).
  - Added `EQBands`, `ClampEQBands`, `eq_preset`, and `eq_bands` to `player.State`, `Manager.SetEQPreset`, `Manager.SetEQBands`, and `POST /api/player/mode`, synced live across all clients over `/api/ws`.
  - Added an **Equalizer** button (`Icons.equalizer`) and Material 3 bottom sheet modal in the **Now Playing** screen (`client/lib/features/player/now_playing_screen.dart`) with **Off (Bit-perfect)**, preset chips, 4 live sliders (`-6.0` to `+6.0 dB` in `0.5 dB` steps), and a **Reset** action in Custom mode.
  - Added unit tests for presets and custom band clamping in `backend/internal/player/dsp_test.go` and updated `backend/internal/player/analyzer_test.go`.

---

## v0.15.2

### Fixes & Improvements
- **Audio Optimize v2 Loudness & EQ Tuning**:
  - Bumped `AnalysisVersion` from `1` to `2` in `backend/internal/player/analyzer.go` so existing servers automatically re-analyze their library in the background with updated parameters.
  - Raised target active RMS loudness from `-16.0` to `-12.5 dBFS` and peak ceiling from `-1.0` to `-0.3 dBFS` (`analyzer.go` and `dsp.go`) so modern CD masters preserve their natural volume and punch instead of sounding quieter and thinner against bit-perfect playback.
  - Replaced phase-shifted residual mid-band subtraction in `AnalyzeStreamer` with a parallel bandpass biquad centered at `1000 Hz` for accurate tonal balance estimation.
  - Clamped per-track shelf EQ trims to `[0.0, +3.5] dB` (baselines `+2.0 dB` low warmth / `+1.8 dB` air) so bass and air are never cut below neutral, and removed the `-0.8 dB` dip at `3.2 kHz` in `dsp.go` to preserve vocal and piano presence.

---

## v0.15.1

### Fixes & Improvements
- **Connected Server Info & Optimization Progress in Settings**:
  - Added `TrackAnalysisStats` and `GetTrackAnalysisStats` in `backend/internal/db/db.go` returning total track count and tracks analyzed at `>= AnalysisVersion`.
  - Added authenticated `GET /api/library/stats` endpoint (`backend/internal/server/server.go`) returning `total_tracks`, `analyzed_tracks`, `analysis_version`, `version`, and `audio_mode`, covered by `TestLibraryStatsEndpoint`.
  - Added `LibraryStats` model (`client/lib/core/models.dart`) and `ApiClient.getLibraryStats()` (`client/lib/core/api_client.dart`).
  - Updated the connected server card in **Settings** (`client/lib/features/settings/settings_screen.dart`, both Web and Native modes) to show total audio files, optimized count/percentage with a progress bar, server version, audio mode, and a manual refresh button.

---

## v0.15.0

### Highlights
- **Audio Optimize Playback DSP (Pure Go, CGO-Free)**:
  - Added `MasteringStreamer` (`backend/internal/player/dsp.go`) applying non-destructive real-time playback optimization across all supported hardware and platforms (`linux/amd64`, `linux/arm64`, `windows/amd64`):
    - **Subtle Mastering EQ:** 28 Hz sub-rumble high-pass, 110 Hz warm low shelf, 3.2 kHz gentle presence dip, and 10.5 kHz air high shelf.
    - **Loudness Normalization:** Hybrid mode using exact static per-track gain when analyzed (zero pumping, original dynamics preserved) with automatic fallback to a noise-gated adaptive RMS follower targeting `-16 dBFS` for unanalyzed tracks, live `cdda://` CDs, and `radio://` streams.
    - **Soft-Knee Peak Limiter:** Stereo-linked envelope with `tanh` soft saturation above `-2.5 dBFS` and a `-1.0 dBFS` ceiling.
    - **Bit-Perfect Bypass:** Toggling off passes samples straight through unmodified without restarting playback.
  - Added `optimize` mode to `player.State`, `player.Player.SetMode`, and `POST /api/player/mode`, synced across all clients over `/api/ws`.
  - Added an **Audio Optimize** toggle button (`Icons.auto_fix_high`) in the **Now Playing** screen AppBar (`client/lib/features/player/now_playing_screen.dart`), disabled automatically during local offline playback.
- **Whole-Track Audio Analysis & SQLite Persistence**:
  - Added the `track_analysis` sidecar table (`ON DELETE CASCADE` on `tracks.sha256`) and query helpers (`UpsertTrackAnalysis`, `GetTrackAnalysis`, `ListUnanalyzedTracks`) in `backend/internal/db/db.go` storing `rms_db`, `peak_db`, `gain_db`, `eq_low_db`, `eq_high_db`, `version`, and `analyzed_at`.
  - Added `AnalyzeStreamer`, `AnalyzeFile`, and `AnalyzerService` (`backend/internal/player/analyzer.go`) running a single low-priority background worker that gently analyzes tracks on upload, CD import, startup backfill (after 15s), and on-play for unanalyzed tracks.
  - Added unit tests in `backend/internal/player/dsp_test.go` and `backend/internal/player/analyzer_test.go`, and updated `backend/internal/player/manager_test.go` and `backend/internal/server/server_test.go`.

---

## v0.14.0

### Highlights
- **Multi-Server Connections (Single Active Connection)**:
  - Added `ServerProfile` persistence in `SharedPreferences` (`dropdeck_servers` and `dropdeck_active_server_id`) with automatic one-time migration from legacy single-server keys, keeping legacy keys mirrored for compatibility (`client/lib/core/settings_service.dart`).
  - Allowed multiple saved server profiles (including multiple accounts sharing the same server URL, keyed by unique ID) while enforcing at most one active connection at a time.
  - Added `saveServerProfile`, `deleteServerProfile`, and `connectToServer` to `DropDeckController` (`client/lib/core/controller.dart`): switching servers cleanly disconnects from the previous server, clears its cached token, remote stars (`starredSha256s`), `remoteStarredTracks`, `cdSettings`, and server-synced hidden items while preserving local stars and local-only hidden items.
  - Replaced the native single-server form in **Settings** with a **Saved Servers** section, connection status card, `"Saved"` badge on matching LAN discovery results, and a reusable Add/Edit Server dialog (`client/lib/widgets/server_profile_dialog.dart`, `client/lib/features/settings/settings_screen.dart`).
  - Reused the *"Stop remote playback?"* dialog when switching away from a playing server, and applied name-only edits to the active server live while offering **Save & Reconnect** for URL/username/password changes. Web mode remains single-origin and unchanged.
  - Updated `client/test/settings_screen_test.dart` and added `client/test/multi_server_test.dart` covering migration, persistence, switching isolation, live edits, and profile deletion.

---

## v0.13.0

### Highlights
- **Per-User Rule-Based Hiding (Tracks, Albums & Artists)**:
  - Added per-user rule-based hiding across both local and remote libraries, backed by the new `user_hidden_items` SQLite table and `GET`/`PUT`/`DELETE /api/hidden` endpoints (`backend/internal/db/db.go`, `backend/internal/server/server.go`, `backend/internal/openapi/openapi.yaml`).
  - Excluded hidden tracks, albums (strict normalized `(album, album_artist)` pair), and artists from `GET /api/tracks`, `/api/artists`, `/api/albums`, and `/api/search` by default unless `?include_hidden=true` is passed; existing playlists, stars, and playback remain unaffected.
  - Added offline-first client persistence (`SharedPreferences`) with `pendingSync` queue flushed on reconnect, account-switching isolation (clearing server-synced rules while preserving local-path hides), and silent fallback for older servers without `/api/hidden` (`client/lib/core/controller.dart`, `client/lib/core/settings_service.dart`).
  - Added immediate hide actions with **Undo** SnackBars across the track context sheet, Artists tab, Albums tab, and batch selection bar, a **Show hidden** toggle in the Library filter menu (online and offline), dimmed styling for hidden items, and a dedicated **Hidden items** manager screen in **Settings** (`client/lib/features/settings/hidden_items_screen.dart`).
- **Edit Track Info & Batch Change Album/Artist (CGO-Free TagLib)**:
  - Added embedded audio tag rewriting in the Go backend using `go.senan.xyz/taglib` (pure-Go Wasm / `wazero` — 100% `CGO_ENABLED=0`, zero external `ffmpeg` dependency) via temp-file copy and atomic swap (`backend/internal/library/library.go`).
  - Added transactional SHA-256 re-keying (`Store.RekeyAndUpdateTrack`) that preserves `track_uploaders`, `user_stars`, `track_lyrics`, `user_hidden_items`, cached cover art, and `tracks_fts`, returning `409 Conflict` if rewritten bytes collide with an existing track.
  - Added `playlist.Service.ReplaceTrackSHA256s` and `player.Player.ReplaceTrackInQueue` so playlists and active queues stay synced when a track's SHA-256 changes.
  - Added `PATCH /api/tracks/{sha256}` (single track edit) and `POST /api/tracks/metadata` (best-effort batch edit for `artist`, `album`, and/or `album_artist`), documented in `backend/internal/openapi/openapi.yaml`.
  - Added local-only metadata overrides (`SharedPreferences`) and updated `LibraryTrack` precedence (`override > remoteTrack > localTrack`) so server edits always win over stale local tags (`client/lib/core/models.dart`).
  - Added Material 3 **Edit track info** and **Batch edit** dialogs (with independent per-field checkboxes) accessible from the track context sheet, selection mode, Artists tab, and Albums tab (`client/lib/widgets/edit_metadata_dialog.dart`).

---

## v0.12.1

### Fixes & Improvements
- **Release ALSA PCM Device When Idle or Stopped**:
  - Updated the Linux ALSA backend (`backend/internal/player/beep_backend_linux.go`) to probe hardware on startup and immediately close the PCM handle (`closePCM()`), drop and close it on `Stop()`, and reopen/reconfigure it automatically on `Play()`—allowing exclusive-mode players (such as Raspotify on `hw:0,0`) to share the DAC without stopping the `dropdeck` service.
  - Updated `Manager.onTrackFinished` (`backend/internal/player/manager.go`) to call `backend.Stop()` when a radio stream ends or the queue finishes naturally so ALSA is released automatically.
  - Added unit test coverage in `backend/internal/player/beep_backend_linux_test.go` (`TestStopReleasesAndReconfigureReopensPCM`).

---

## v0.12.0

### Highlights
- **Hi-Res & Bit-Exact Linux ALSA Playback**:
  - Upgraded the CGO-free Linux ALSA backend (`backend/internal/player/beep_backend_linux.go`) to output 32-bit PCM (`S32_LE`) with automatic fallback to `S16_LE`, preserving full 24-bit dynamic range for hi-res FLAC and WAV files on compatible DACs (such as the HiFiBerry DAC+ Pro).
  - Added native sample-rate switching on `Play()` so ALSA reopens and configures directly to the track's sample rate with `soft_resample = 0` first (falling back in order: `S32_LE/direct` → `S32_LE/soft_resample` → `S16_LE/direct` → `S16_LE/soft_resample` → configured default sample rate).
  - Preserved gapless playback behavior: with Gapless **Off** (default), every track switches to its native sample rate with zero resampling; with Gapless **On**, same-rate tracks stay both gapless and bit-exact while mixed-rate transitions seamlessly resample.
  - Raised the fallback `beep.Resample` quality from `4` to `6`, logged negotiated ALSA device/format/rate/soft-resample settings on reconfiguration, and added unit tests in `backend/internal/player/beep_backend_linux_test.go`.

---

## v0.11.0

### Highlights
- **Web UI Login Popup & Settings Logout**:
  - Replaced the `Connection Settings` form on the Web client (`client/lib/features/settings/settings_screen.dart`) with a persistent non-dismissible modal login popup (`client/lib/widgets/web_login_dialog.dart`) prompting for username and optional password, while keeping the native mobile/desktop client unchanged.
  - Persisted Web sessions via bearer token without storing plaintext passwords in browser `localStorage`, always targeting `Uri.base.origin` (`client/lib/core/settings_service.dart`), with a startup loading state (`DropDeckController.initializing`) in `client/lib/app.dart` to prevent login popup flashes on reload.
  - Added an **Account** section with a **Log out** button in Web Settings (`DropDeckController.disconnect(clearCredentials: true)`) that revokes the session without interrupting remote music playback and immediately brings back the login popup to switch users, with widget test coverage in `client/test/web_auth_test.dart`.
- **Embedded OpenAPI 3.0.3 Spec & Swagger UI**:
  - Added pure-Go embedded OpenAPI 3.0.3 specification (`backend/internal/openapi/openapi.yaml`, `backend/internal/openapi/openapi.go`) documenting all DropDeck REST and WebSocket endpoints, security schemes (`BearerAuth`, `BasicAuth`, `TokenQuery`), and schemas.
  - Exposed public `GET /api/openapi.yaml` and interactive Swagger UI at `GET /api/docs` / `GET /api/docs/` in `backend/internal/server/server.go`, updated `docs/api.md`, and added spec/routing tests in `backend/internal/server/openapi_test.go`.

### Fixes & Improvements
- **Reliable Audio CD Eject**:
  - Hardened Linux CD eject (`backend/internal/cd/drive_linux.go`) to unlock the drive door (`CDROM_CLEAR_OPTIONS`, `CDROM_LOCKDOOR`), verify tray ejection via `CDROM_DRIVE_STATUS`, and fall back to a 3-step SCSI `SG_IO` eject sequence (`ALLOW_MEDIUM_REMOVAL` → `START_STOP` wake → `START_STOP` `LoEj`) and the system `eject` CLI.
  - Hardened Windows CD eject (`backend/internal/cd/drive_windows.go`) with read/write handle fallback, volume lock/dismount (`FSCTL_LOCK_VOLUME`, `FSCTL_DISMOUNT_VOLUME`), media removal unlock (`IOCTL_STORAGE_MEDIA_REMOVAL`), retry, and post-eject verification (`IOCTL_STORAGE_CHECK_VERIFY`).
  - Serialized `Service.Eject()` against `pollOnce()` (`ejecting` / `ejectGen`) and waited for cancelled CD import jobs (`importDone`) in `backend/internal/cd/service.go` and `backend/internal/cd/importer.go` so stale polls cannot briefly hide and re-show the CD tab, with regression tests in `backend/internal/cd/eject_test.go` and `backend/internal/cd/drive_linux_test.go`.

---

## v0.10.1

### Fixes & Improvements
- **Web-Only Upload Icon**:
  - Restricted the Library screen upload button in `client/lib/features/library/library_screen.dart` to `kIsWeb && c.connected` so it is hidden in native mobile/desktop apps.
- **Release Artifact Filtering**:
  - Updated `.github/workflows/release.yml` to explicitly publish only `dropdeck-linux-arm64`, `dropdeck-linux-amd64`, `dropdeck.apk`, and `SHA256SUMS.txt` on GitHub Releases, excluding intermediate `dropdeck-web-dist` `.html`/`.js`/`.json` files.

---

## v0.10.0

### Highlights
- **Built-in Web Client & Embedded Server UI (Closes #25)**:
  - Compiled the Flutter client for Web (`flutter build web --release`) and embedded the static bundle into the CGO-free Go backend binary via `//go:embed` (`backend/internal/webui`), serving the SPA with `index.html` fallback and `Cache-Control: no-cache` for non-`/api/` routes in `Server.Handler()`.
  - Eliminated direct `dart:io`, `dart:isolate`, and `web_socket_channel/io.dart` dependencies across the Flutter client using `if (dart.library.io)` conditional imports (`*_io.dart` / `*_stub.dart`), stubbing local library scanning, local playback (`NoopLocalPlaybackEngine`), UDP LAN discovery, and local cover-art file reads on Web.
  - Defaulted the Web client server URL to `Uri.base.origin`, added browser-based audio file uploads via `file_picker` (`ApiClient.computeBytesSha256` & `ApiClient.uploadBytes` with `/api/tracks/check` deduplication), disabled track downloads on Web, and hid LAN scan and local music library settings in `SettingsScreen` on Web.
  - Updated CI (`.github/workflows/ci.yml`) and release automation (`.github/workflows/release.yml`) to build Flutter Web assets and embed them into `dropdeck-linux-arm64` and `dropdeck-linux-amd64` release binaries.

---

## v0.9.1

### Fixes & Improvements
- **Opus & Ogg Multi-Page Cover Art Parsing**:
  - Fixed `LocalTagReader` (`client/lib/core/local_tag_reader.dart`) failing to read embedded `METADATA_BLOCK_PICTURE` cover art (and multi-page comments) from downloaded CD-import `.opus` and `.ogg` files when the `OpusTags` / Vorbis comment packet spans multiple `OggS` pages.
  - Added RFC 3533 Ogg page reassembly (`_extractOggCommentPayload` / `_reassembleOggPacketAfterSig`) to strip `OggS` page headers across continuation pages before decoding Vorbis comments and Base64 picture blocks, with regression tests in `client/test/local_tag_reader_test.dart`.
- **Remote Cover Art Fallback for Local Tracks**:
  - Added optional remote cover art fallback (`api` + `remoteSha256`) to `CoverArtWidget.local` and `AmbientCoverBackdrop.local` in `client/lib/widgets/cover_art.dart` (wired across `LibraryScreen`, `TrackContextSheet`, `NowPlayingScreen`, and `MiniPlayer`) so connected clients fall back to server artwork whenever a local file has no embedded cover art.

---

## v0.9.0

### Highlights
- **Download Remote Tracks, Albums & Playlists (Closes #16)**:
  - Added backend `GET /api/tracks/{sha256}/download` endpoint streaming stored 1:1 audio files with `Content-Length`, `Content-Disposition`, `Content-Type`, `X-Track-SHA256`, and `Range` support (bumping `ServerVersion` / `minRequiredServerVersion` to `0.9.0`).
  - Added streamed `ApiClient.downloadTrack` (writing to `.part` temporary files with incremental SHA-256 verification and atomic rename) and sequential `DownloadService` with cancellation, sanitized `<Artist>/<Album>/<Filename>` layout, SHA-aware collision handling, and already-local deduplication.
  - Added Play-Store-compliant default download storage via `path_provider` (app-specific Music directory on Android with zero extra permissions; `<Music>/DropDeck` on desktop), configurable in **Settings → Local Music Library → Download Folder** and automatically scanned by `LocalLibraryService`.
  - Guaranteed downloaded tracks preserve their exact SHA-256 and never appear twice in the unified library (immediate SHA cache & local track registration on completion plus local SHA deduplication in `mergeLibraryTracks`).
  - Added Download actions and live progress banners across the Track Context Sheet, Library Albums/Artists menus, Library multi-select bar, server Playlists list, `PlaylistDetailPage`, and Starred playlist.

### Fixes & Improvements
- **Artist Selection Navigation**:
  - Tapping an artist in `LibraryScreen` now jumps to the **Albums** tab filtered by that artist instead of jumping directly to **Tracks**.
- **Local File Deletion Reliability**:
  - Updated `DropDeckController.deleteLocalTracks` to release active `localPlayer` playback handles before deleting files, persist SHA cache and star cleanup, retry with legacy storage write permission on Android ≤10 (`WRITE_EXTERNAL_STORAGE maxSdkVersion="29"` + `requestLegacyExternalStorage="true"` in `.github/workflows/release.yml`), and display clear failure reasons (including Android 11+ Scoped Storage restrictions on externally-owned files) in `delete_scope_dialog.dart`.

---

## v0.7.0

### Highlights
- **Unified Library & Connection-Driven Playback**:
  - Combined the separate Local Library and Remote screens into a single unified `LibraryScreen`, removing the Local/Remote `SegmentedButton` switcher and the separate **Remote** bottom navigation tab.
  - Playback routing is now strictly driven by server connection state: connected always plays on the remote server (pausing local audio automatically); disconnected plays locally and displays only local files.
  - Reordered Library tabs to **Artists → Albums → Tracks** (tapping an artist filters and jumps to **Tracks**).
  - Added a funnel filter (`Off` / `My music`) next to the search bar when connected (`Off` shows all local + remote tracks; `My music` shows all local tracks + remote tracks uploaded/claimed by the current user across Artists, Albums, and Tracks).
  - Added persistent SHA-256 local file hash caching (`SharedPreferences`) and paginated remote track loading (`listAllTracks`) to deduplicate tracks present both locally and remotely across app restarts, with clear cloud status icons on both **Tracks** and expanded **Albums** rows (`Icons.cloud_done` for local+remote, `Icons.cloud_outlined` for remote-only, no icon for local-only, and a spinner during on-demand upload).
  - Unified supported audio formats across local and remote to `.mp3`, `.flac`, `.ogg`, `.opus`, and `.m4a` (dropping `.wav` locally and adding local `.opus` `OpusTags` and `.m4a` MP4 `ilst` metadata & cover art parsing).
- **Dynamic Navigation & Settings Connect/Disconnect**:
  - Bottom navigation now shows **CD** (when disc is present), **Radio**, and **Playlists** only while connected, hiding them when disconnected and falling back cleanly to **Library**.
  - Added explicit **Disconnect** (and **Save & Reconnect** when edited) controls on `SettingsScreen` with persisted `autoConnect` handling (preserving saved server URL/credentials while staying disconnected across restarts/resumes until reconnected), plus a confirmation prompt to stop remote playback if music is currently playing when disconnecting.

### Fixes & Improvements
- **Perceptual Volume Slider Scaling**:
  - Updated Linux ALSA mixer control (`backend/internal/player/alsa_mixer_linux.go`) to probe and use `amixer -M` (`--mapped-volume`) so `0%–100%` follows ALSA's perceptual loudness curve instead of linear raw hardware dB registers (fixing silence below ~80%).
  - Smoothed the software volume fallback curve (`volumeToGain` exponent `2.5` → `2.0`) in `backend/internal/player/beep_common.go`.

---

## v0.6.2

### Fixes & Improvements
- **Fix Radio Stream Startup Deadlock on ICY Metadata Streams**:
  - Fixed `502 timed out waiting for radio stream audio` on streams with `Icy-Metaint` metadata (such as `Sunshine Live`) caused by a startup deadlock where `icyReader` synchronously invoked `onTitle` → `player.Manager.UpdateTrackArtist` (`m.mu.Lock()`) while `ReplaceQueueAndPlayAt` was still holding `m.mu` waiting for the first PCM frame from `OpenLiveStream`.
  - Decoupled ICY title updates in `backend/internal/radio/streamer.go` via a non-blocking, coalescing per-stream dispatcher (`titleCh` + `runTitleDispatcher`) so metadata updates never block audio ingestion or FFmpeg piping, and guarded `player.Manager.UpdateTrackArtist` against stopped streams.
  - Added regression tests covering caller-mutex contention on `onTitle` (`TestOpenLiveStreamOnTitleCallbackCannotDeadlockStartup`) and live `Sunshine Live` verification in `backend/internal/radio/live_test.go`.

---

## v0.6.1

### Fixes & Improvements
- **Reliable Internet Radio Stream Startup**:
  - Fixed `502 timed out waiting for radio stream audio` on streams such as `bigFM Tomorrowland One World Radio` by switching radio HTTP clients to a fresh HTTP/2-capable TLS transport (`RenegotiateFreelyAsClient`), extending the startup wait timeout (`15s`), adding low-latency FFmpeg probing flags (`-fflags +nobuffer -probesize 8192 -analyzeduration 300000 -flush_packets 1`), and adding a `6s` watchdog that automatically falls back from piped FFmpeg to direct FFmpeg streaming.
  - Added `Content-Type`-based `.m3u`, `.pls`, and HLS (`#EXT-X-`) playlist resolution for extensionless radio URLs, fixed `.pls` INI parsing, added diagnostic stderr logging, and added an opt-in live radio test (`DROPDECK_LIVE_RADIO_TEST=1`).
- **App Sleep/Wake State Preservation & Active Playback Sync**:
  - Added periodic WebSocket ping keepalives (`25s` backend / `20s` client), automatic `WidgetsBindingObserver` resume reconnection (`handleAppResumed`), and immediate remote player state refresh (`refreshRemotePlayerState`) so waking the app immediately reflects what is playing on the backend without requiring extra Android permissions or background services.
  - Switched the main tab shell to a lazy `IndexedStack` and introduced a transient `reconnecting` state so loaded Library, Playlists, Radio, and CD screens stay intact across screen-off/sleep instead of wiping and reloading on wake.
- **Audio CD Lookup Accuracy & Reset to Default Track Names**:
  - Fixed MusicBrainz fuzzy TOC fallback matching unrelated albums by decoding MusicBrainz track durations (`length`), strictly validating fuzzy matches against CD TOC track durations (requiring 3+ tracks, exact track count, ≤ 5s max per-track delta, ≤ 2.5s average delta, ≤ 10s total disc delta), prioritizing exact DiscID matches, removing the wrong-track-count `media[0]` fallback, and versioning disk metadata caches (`CacheVersion = 2`) to invalidate stale pre-fix entries.
  - Added `POST /api/cd/reset` (`Service.ResetMetadata`) with async lookup/cover generation guards and a **Reset Names** button on the CD screen to clear wrong album/cover metadata and restore default `Track 1`, `Track 2`, ... names at any time.

---

## v0.6.0

### Highlights
- **Internet Radio Search & Direct Backend Playback (Closes #10)**:
  - Pure-Go (`CGO_ENABLED=0`) `backend/internal/radio` service integrating with the Radio Browser API (automatic DNS/mirror discovery plus optional `--radio-api-url` / `DROPDECK_RADIO_API_URL` override), supporting **My Country** vs. **International** station search, popular station browsing, cached country list, and disk-cached station favicons (`GET /api/radio/stations/{uuid}/favicon`).
  - Live backend streaming via `radio://` virtual URIs using `ffmpeg` (MP3, AAC/HE-AAC, HLS `.m3u8`, Ogg Vorbis, Opus, FLAC, legacy Shoutcast v1) with a pure-Go `beep/v2` fallback (MP3, Ogg Vorbis, FLAC), `.m3u`/`.pls` playlist resolution, a decoupled PCM ring buffer to prevent audio lock stalls, and live ICY `StreamTitle` updates broadcast over `/api/ws`.
  - Live-stream safeguards in `player.Manager` (skip gapless preload, no-op seek, clean disconnect on Pause + live reconnect on Resume) and new `/api/radio/*` REST endpoints (`search`, `countries`, `favorites`, `play`, `favicon`).
- **Favourite Radio Streams & Client UI (Closes #10)**:
  - Per-user `user_radio_favorites` SQLite persistence synced to the Flutter client.
  - Added a dedicated **Radio** tab (`RadioScreen`) with debounced search, **My Country (`XX`)** / **International** `SegmentedButton`, and a searchable persisted country picker.
  - Displayed **Favourite Radio** directly on `PlaylistsScreen` with a **Search Radio** shortcut, one-tap playback queuing favourites for Next/Previous station zapping, and quick favourite removal.
  - Updated `MiniPlayerBar`, `NowPlayingScreen`, and `CoverArtWidget` with `Radio` source badges, station favicons, `LIVE` indicator + elapsed listening time (replacing seek slider and hiding lyrics), and Favourite Radio toggling.

---

## v0.5.0

### Highlights
- **UI Core Declutter & Pull-to-Refresh (PR #19, Closes #12)**:
  - Removed the Gapless chip, Local Folders icon button, and manual refresh buttons from `LocalLibraryScreen` and `PlaylistsScreen`, replacing manual refreshes with `RefreshIndicator` pull-to-refresh across Local Library, Remote Library, and Playlists (including empty states).
  - Centered and balanced the `SegmentedButton<PlaybackTarget>` (`Local` / `Remote`) switcher at the top of `LocalLibraryScreen`.
  - Moved Local Music Folders management (with manual **Rescan Library** and live track/folder counts) into a dedicated **Local Music Library** section in `SettingsScreen`.
- **Mini Player & Now Playing Visuals (PR #19, Closes #12)**:
  - Enlarged cover art (`48dp`) and transport/action icons in `MiniPlayerBar` with a route-scoped `Hero` cover art transition and smooth bottom-to-top slide-up route into `NowPlayingScreen`.
  - Removed the `"Now Playing (...)"` header text, switched to a transparent `AppBar` with a downward dismiss chevron (plus swipe-down-to-dismiss), replaced `Icons.all_inclusive` with `Icons.waves` for Gapless playback, added `AmbientCoverBackdrop` behind the player, and maximized cover art responsively with `LayoutBuilder`.
- **Unified Track Context Bottom Sheet (PR #19, Closes #12)**:
  - Replaced per-screen popup menus and added unified `⋮` track menus (`showTrackContextSheet`) across Local Tracks/Albums, Remote Tracks/Albums, Starred, and Playlist Detail views with Play, Play Next, Add to Queue, live Star/Unstar, Add to Playlist, Remove from Playlist (in user playlists), and expandable **Track Info** metadata.

---

## v0.4.1

### Fixes & Improvements
- **Linux Audio CD Detection & Permissions (PR #11)**:
  - Fixed Linux `CDROM_DRIVE_STATUS` ioctl slot argument (`CDSL_CURRENT`), `cdte_ctrl` audio track bitfield detection, and TOC fallback when `CDROM_DRIVE_STATUS` is unsupported by USB drives.
  - Added the `dropdeck` service user to the `cdrom` group in `deploy/install-latest.sh` and `deploy/systemd/install.sh`, added backend drive diagnostic logging, and surfaced live CD drive status/errors in Flutter Settings.
- **Dropout-Free Direct CD Playback (PR #11)**:
  - Added a lazy-started ~4s asynchronous read-ahead buffer in `CDDAStreamer` and paused background CD polling during active CD playback to eliminate periodic audio dropouts.
- **CD Import Album Track Ordering & Tagging (PR #11)**:
  - Emitted standard Vorbis/Opus `tracknumber`, `tracktotal`, and `albumartist` metadata keys during `ffmpeg` CD import and added resilient raw-tag fallbacks in `backend/internal/library` so imported `.opus`/`.ogg` albums preserve track order.
- **Reliable MusicBrainz & Cover Art Lookup (PR #11)**:
  - Added 4-attempt MusicBrainz retry with `Retry-After`/exponential backoff, `&toc=` fuzzy matching fallback, persistent `<discID>.json` disk caching, and non-blocking asynchronous cover art downloads, plus distinct lookup error vs. disc-not-found messages in the CD screen.
- **Remote Queue & Playlist Fixes (PR #11)**:
  - Queued the full visible list/album context when tapping tracks in Remote Tracks and Remote Album views, added on-demand sync fallback for Next/Previous in Local-Remote mode, and restored opening `PlaylistDetailPage` on tap from Remote → Playlists.
- **Android In-Place APK Updates (PR #11)**:
  - Configured persistent release keystore signing and tag-derived monotonic `versionCode` / `versionName` in `.github/workflows/release.yml` so future Android APKs update in place without uninstalling.

---

## v0.4.0

### Highlights
- **Audio CD Playback & Library Import (PR #7)**:
  - Pure-Go (`CGO_ENABLED=0`) Linux `ioctl` and Windows `DeviceIoControl` optical drive support with automatic disc detection, MusicBrainz DiscID lookup, Cover Art Archive cover caching, and direct `CDDAStreamer` playback.
  - Streaming `ffmpeg`-based compressed CD import (default Opus 160 kbps VBR; configurable Opus/Ogg Vorbis/MP3/AAC), RFC 7845 `METADATA_BLOCK_PICTURE` cover embedding for Opus/Ogg, `.opus`/`.m4a` playback support, and FTS5-indexed import comment tag (`CD-Import` default).
  - Added `/api/cd/*` REST endpoints, live `cd_state` WebSocket updates, CLI/env defaults (`--cd-device`, `--ffmpeg-path`, `--cd-import-format`, `--cd-import-bitrate`, `--cd-import-tag`), dynamic **CD** tab in the Flutter client, and persisted **CD Import Settings** in Settings.
- **Track Lyrics with Synced Playback View (PR #8)**:
  - Backend `track_lyrics` SQLite table (`ON DELETE CASCADE`), pure-Go `lrclib.net` fetcher (`/api/get` + `/api/search` duration-matched fallback + embedded `dhowden/tag` fallback) with non-blocking background worker on upload/CD import, `GET /api/tracks/{sha256}/lyrics` (`?refresh=1`), and `--lyrics-enabled` / `--lyrics-api-url` config flags.
  - Client LRC parser (`LrcParser`), backend/sidecar `.lrc`/direct `lrclib.net` lookup, and Cover Art ↔ Lyrics toggle on the Now Playing screen with highlighted auto-scrolling synced lyrics, manual scroll pause + `"Sync"` chip, tap-to-seek, and 150ms remote position interpolation.
- **Playlist Playback Improvements (PR #8)**:
  - Keep `MiniPlayerBar` visible when opening Starred and custom playlists.
  - Added `start_index` support to `POST /api/playlists/{id}/play` and replaced numeric track indices in playlists with `"Play from here"` play buttons so playback can start from any track.

---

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
