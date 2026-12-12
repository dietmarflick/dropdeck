# DropDeck Agent Instructions

## Architectural Guardrails

1. **Pure Go / CGO-Free Backend:**
   - The Go backend in `/backend` MUST compile with `CGO_ENABLED=0` for `linux/amd64`, `linux/arm64`, and `windows/amd64`.
   - Do NOT introduce any dependency requiring CGO (e.g., `mattn/go-sqlite3`, C-wrapped FFmpeg/Opus/PortAudio).
   - Persistence uses `modernc.org/sqlite` (WAL mode + `busy_timeout=5000`).
   - Audio playback uses `github.com/gopxl/beep/v2` (wrapping `github.com/ebitengine/oto/v3`) behind the `player.Player` interface, with a `NoopPlayer` implementation for headless/CI tests.

2. **Global Deduplication & Attribution:**
   - Audio files are stored once at `<data_dir>/tracks/<sha256>.<ext>` (lossless 1:1 copy).
   - Never duplicate audio files per user. Track attribution is recorded in `tracks.uploaded_by` (initial uploader) and `track_uploaders` (all users who uploaded/claimed the track).
   - Playlists are stored per user as JSON files in `<data_dir>/users/<username>/playlists/<id>.json` and indexed in SQLite for fast search.

3. **Flutter Client Conventions:**
   - Use Material 3 dark-first theming (`ThemeData(useMaterial3: true, brightness: Brightness.dark)`).
   - Keep platform-agnostic file picking (`file_picker`) and local settings persistence (`shared_preferences`).
   - All playback state UI must react to the WebSocket stream (`/api/ws`) rather than polling REST endpoints.

## Project Structure

- `/backend/cmd/dropdeck` – Binary entrypoint.
- `/backend/internal/auth` – User management, bcrypt passwords, bearer/basic auth.
- `/backend/internal/config` – Runtime configuration.
- `/backend/internal/db` – SQLite schema, migrations, FTS5 search, library aggregations.
- `/backend/internal/library` – SHA-256 check, 1:1 storage, `dhowden/tag` metadata & decoder duration.
- `/backend/internal/player` – `Player` interface, `BeepPlayer`, `NoopPlayer`, queue/shuffle/repeat state machine.
- `/backend/internal/playlist` – Per-user playlist JSON storage & SQLite index sync.
- `/backend/internal/server` – `net/http` handlers and middleware.
- `/backend/internal/ws` – `coder/websocket` hub and state broadcaster.
- `/client/lib` – Flutter application organized by `core/`, `features/`, and `widgets/`.

## Running Tests, Builds & Linters

### Backend
```bash
cd backend
CGO_ENABLED=0 go test ./...
CGO_ENABLED=0 go vet ./...
CGO_ENABLED=0 go build ./cmd/dropdeck
```

### Client
```bash
cd client
flutter pub get
flutter analyze
flutter test
```
