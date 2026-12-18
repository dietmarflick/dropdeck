# DropDeck API Reference

## Interactive Docs & OpenAPI Spec

- **Swagger UI:** `GET /api/docs` (interactive API explorer, public)
- **OpenAPI 3.0.3 Spec (YAML):** `GET /api/openapi.yaml` (public)

## Authentication

All protected `/api/*` endpoints require either:
- `Authorization: Bearer <token>` (obtained from `POST /api/auth/login`), or
- `Authorization: Basic <base64(username:password)>`.

## Endpoints

| Area | Method & Path | Description |
| :--- | :--- | :--- |
| **Health** | `GET /api/health` | Public server health and audio mode check |
| **Auth** | `POST /api/auth/login` | Login or register user, returns bearer token |
| | `POST /api/auth/logout` | Invalidate current bearer token |
| | `POST /api/auth/password` | Set or update user password |
| **Upload & Dedup** | `POST /api/tracks/check` | Check if SHA-256 exists; claims uploader attribution if found |
| | `POST /api/tracks/upload` | Stream 1:1 audio file upload (`X-Filename` header) |
| **Library & Search** | `GET /api/tracks` | List tracks (`sort`, `order`, `uploaded_by`, `artist`, `album`, `limit`, `offset`) |
| | `GET /api/tracks/{sha256}/download` | Stream stored 1:1 audio track with `Content-Length` and `Content-Disposition` |
| | `GET /api/tracks/{sha256}/cover` | Fetch cached embedded cover art |
| | `GET /api/artists` | List artist summaries |
| | `GET /api/albums` | List album summaries (optional `artist` filter) |
| | `GET /api/search` | FTS5 prefix search across tracks, artists, albums, playlists (`q`) |
| **Stars** | `GET /api/stars` | List tracks starred by the authenticated user |
| | `PUT /api/stars/{sha256}` | Star or unstar a track (`{"starred": true\|false}`) |
| **Internet Radio** | `GET /api/radio/search` | Search Radio Browser stations (`q`, `scope=country\|international`, `country`, `limit`, `offset`) |
| | `GET /api/radio/countries` | List countries with station counts |
| | `GET /api/radio/favorites` | List authenticated user's favourite radio stations |
| | `PUT /api/radio/favorites/{uuid}` | Add or update a favourite radio station |
| | `DELETE /api/radio/favorites/{uuid}` | Remove a favourite radio station |
| | `POST /api/radio/play` | Start streaming a radio station on the backend (`station` or `station_uuid`, optional `queue_stations`) |
| | `GET /api/radio/stations/{uuid}/favicon` | Cached proxy for station favicon image |
| **Playlists** | `GET /api/playlists` | List user's playlists |
| | `POST /api/playlists` | Create a playlist |
| | `GET /api/playlists/{id}` | Get playlist details and resolved tracks |
| | `PUT /api/playlists/{id}` | Update playlist name or track list |
| | `DELETE /api/playlists/{id}` | Delete playlist |
| | `POST /api/playlists/{id}/play` | Play playlist (`{"replace_queue": true\|false}`) |
| **Player** | `GET /api/player/state` | Current playback state and queue |
| | `POST /api/player/play` | Play a track (`{"sha256": "..."}`) |
| | `POST /api/player/pause` | Pause playback |
| | `POST /api/player/resume` | Resume playback |
| | `POST /api/player/stop` | Stop playback |
| | `POST /api/player/next` | Skip to next track in queue |
| | `POST /api/player/previous` | Return to previous track |
| | `POST /api/player/seek` | Seek within current track (`{"position_ms": ...}`) |
| | `POST /api/player/volume` | Set playback/mixer volume (`0.0`–`1.0`) |
| | `POST /api/player/mode` | Set `shuffle`, `repeat`, or `gapless` |
| | `POST /api/player/queue` | Modify queue (`add`, `play_next`, `remove`, `clear`, `replace`) |
| **Audio CD** | `GET /api/cd/state` | Current CD drive, disc, metadata, and import job state |
| | `POST /api/cd/lookup` | Refresh MusicBrainz lookup or select a release (`{"release_id": "..."}`) |
| | `POST /api/cd/reset` | Clear fetched CD metadata/cover cache and reset track names to `Track 1`, `Track 2`, ... |
| | `GET /api/cd/cover` | Fetch cached Audio CD cover art (`?disc_id=...`) |
| | `POST /api/cd/play` | Play Audio CD directly from track (`{"track_number": 1}`) |
| | `POST /api/cd/eject` | Eject current Audio CD |
| | `POST /api/cd/import` | Start ripping/importing CD tracks into library |
| | `POST /api/cd/import/cancel` | Cancel an active CD import job |
| | `GET /api/cd/settings` | Get persisted CD import format/bitrate/tag/device settings |
| | `PUT /api/cd/settings` | Update CD import settings |
| **Live Sync** | `GET /api/ws?token=...` | WebSocket stream broadcasting `player_state` and `library_updated` |
