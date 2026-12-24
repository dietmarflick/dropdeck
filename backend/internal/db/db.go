package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
	"unicode"

	_ "modernc.org/sqlite"
)

var (
	ErrNotFound = errors.New("not found")
	ErrConflict = errors.New("conflict")
)

// Store wraps the SQLite database connection and provides library/user queries.
type Store struct {
	db *sql.DB
}

type User struct {
	Username     string    `json:"username"`
	PasswordHash string    `json:"-"`
	HasPassword  bool      `json:"has_password"`
	CreatedAt    time.Time `json:"created_at"`
}

type Track struct {
	SHA256           string     `json:"sha256"`
	Ext              string     `json:"ext"`
	OriginalFilename string     `json:"original_filename"`
	Title            string     `json:"title"`
	Artist           string     `json:"artist"`
	Album            string     `json:"album"`
	AlbumArtist      string     `json:"album_artist"`
	Comment          string     `json:"comment"`
	TrackNumber      int        `json:"track_number"`
	DurationMs       int64      `json:"duration_ms"`
	FileSize         int64      `json:"file_size"`
	UploadedBy       string     `json:"uploaded_by"`
	Uploaders        []string   `json:"uploaders"`
	UploadedAt       time.Time  `json:"uploaded_at"`
	LastPlayedAt     *time.Time `json:"last_played_at,omitempty"`
	PlayCount        int        `json:"play_count,omitempty"`
}

type TrackLyrics struct {
	TrackSHA256  string    `json:"sha256"`
	SyncedLyrics string    `json:"synced_lyrics"`
	PlainLyrics  string    `json:"plain_lyrics"`
	Instrumental bool      `json:"instrumental"`
	Source       string    `json:"source"`
	Status       string    `json:"status"` // found | instrumental | not_found | error
	FetchedAt    time.Time `json:"fetched_at"`
}

type TrackAnalysis struct {
	TrackSHA256 string    `json:"sha256"`
	RMSDB       float64   `json:"rms_db"`
	PeakDB      float64   `json:"peak_db"`
	GainDB      float64   `json:"gain_db"`
	EQLowDB     float64   `json:"eq_low_db"`
	EQHighDB    float64   `json:"eq_high_db"`
	Version     int       `json:"version"`
	AnalyzedAt  time.Time `json:"analyzed_at"`
}

type TrackAnalysisStats struct {
	TotalTracks    int `json:"total_tracks"`
	AnalyzedTracks int `json:"analyzed_tracks"`
}

type RadioStation struct {
	StationUUID string    `json:"station_uuid"`
	Name        string    `json:"name"`
	StreamURL   string    `json:"stream_url"`
	Homepage    string    `json:"homepage,omitempty"`
	Favicon     string    `json:"favicon,omitempty"`
	Country     string    `json:"country,omitempty"`
	CountryCode string    `json:"country_code,omitempty"`
	Tags        string    `json:"tags,omitempty"`
	Codec       string    `json:"codec,omitempty"`
	Bitrate     int       `json:"bitrate,omitempty"`
	Votes       int       `json:"votes,omitempty"`
	ClickCount  int       `json:"click_count,omitempty"`
	CreatedAt   time.Time `json:"created_at,omitempty"`
}

type HiddenItem struct {
	Kind        string    `json:"kind"` // "track" | "album" | "artist"
	Key         string    `json:"key"`
	Label       string    `json:"label,omitempty"`
	SubLabel    string    `json:"sub_label,omitempty"`
	Album       string    `json:"album,omitempty"`
	AlbumArtist string    `json:"album_artist,omitempty"`
	Artist      string    `json:"artist,omitempty"`
	SHA256      string    `json:"sha256,omitempty"`
	CreatedAt   time.Time `json:"created_at"`
}

type ArtistSummary struct {
	Artist     string `json:"artist"`
	TrackCount int    `json:"track_count"`
	AlbumCount int    `json:"album_count"`
}

type AlbumSummary struct {
	Album      string  `json:"album"`
	Artist     string  `json:"artist"`
	TrackCount int     `json:"track_count"`
	Tracks     []Track `json:"tracks,omitempty"`
}

type PlaylistSummary struct {
	ID         string    `json:"id"`
	Username   string    `json:"username"`
	Name       string    `json:"name"`
	TrackCount int       `json:"track_count"`
	UpdatedAt  time.Time `json:"updated_at"`
}

type SearchResult struct {
	Tracks    []Track           `json:"tracks"`
	Artists   []ArtistSummary   `json:"artists"`
	Albums    []AlbumSummary    `json:"albums"`
	Playlists []PlaylistSummary `json:"playlists"`
}

// Open initializes the SQLite database with WAL mode and runs schema migrations.
func Open(path string) (*Store, error) {
	sqldb, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, fmt.Errorf("open sqlite: %w", err)
	}
	// Single writer connection prevents SQLITE_BUSY under concurrent uploads/requests.
	sqldb.SetMaxOpenConns(1)

	pragmas := []string{
		"PRAGMA journal_mode=WAL;",
		"PRAGMA foreign_keys=ON;",
		"PRAGMA busy_timeout=5000;",
	}
	for _, p := range pragmas {
		if _, err := sqldb.Exec(p); err != nil {
			sqldb.Close()
			return nil, fmt.Errorf("exec %s: %w", p, err)
		}
	}

	s := &Store{db: sqldb}
	if err := s.migrate(); err != nil {
		sqldb.Close()
		return nil, fmt.Errorf("migrate: %w", err)
	}
	return s, nil
}

func (s *Store) Close() error {
	return s.db.Close()
}

func (s *Store) migrate() error {
	const schema = `
CREATE TABLE IF NOT EXISTS users (
	username      TEXT PRIMARY KEY,
	password_hash TEXT NOT NULL DEFAULT '',
	created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS tracks (
	sha256            TEXT PRIMARY KEY,
	ext               TEXT NOT NULL,
	original_filename TEXT NOT NULL,
	title             TEXT NOT NULL,
	artist            TEXT NOT NULL,
	album             TEXT NOT NULL,
	album_artist      TEXT NOT NULL DEFAULT '',
	comment           TEXT NOT NULL DEFAULT '',
	track_number      INTEGER NOT NULL DEFAULT 0,
	duration_ms       INTEGER NOT NULL DEFAULT 0,
	file_size         INTEGER NOT NULL DEFAULT 0,
	uploaded_by       TEXT NOT NULL REFERENCES users(username),
	uploaded_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	last_played_at    DATETIME
);

CREATE TABLE IF NOT EXISTS track_uploaders (
	track_sha256 TEXT NOT NULL REFERENCES tracks(sha256) ON DELETE CASCADE,
	username     TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	claimed_at   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	PRIMARY KEY (track_sha256, username)
);

CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
	sha256 UNINDEXED,
	title,
	artist,
	album,
	original_filename,
	comment,
	content='tracks',
	content_rowid='rowid'
);

CREATE TRIGGER IF NOT EXISTS tracks_ai AFTER INSERT ON tracks BEGIN
	INSERT INTO tracks_fts(rowid, sha256, title, artist, album, original_filename, comment)
	VALUES (new.rowid, new.sha256, new.title, new.artist, new.album, new.original_filename, new.comment);
END;

CREATE TRIGGER IF NOT EXISTS tracks_ad AFTER DELETE ON tracks BEGIN
	INSERT INTO tracks_fts(tracks_fts, rowid, sha256, title, artist, album, original_filename, comment)
	VALUES ('delete', old.rowid, old.sha256, old.title, old.artist, old.album, old.original_filename, old.comment);
END;

CREATE TRIGGER IF NOT EXISTS tracks_au AFTER UPDATE ON tracks BEGIN
	INSERT INTO tracks_fts(tracks_fts, rowid, sha256, title, artist, album, original_filename, comment)
	VALUES ('delete', old.rowid, old.sha256, old.title, old.artist, old.album, old.original_filename, old.comment);
	INSERT INTO tracks_fts(rowid, sha256, title, artist, album, original_filename, comment)
	VALUES (new.rowid, new.sha256, new.title, new.artist, new.album, new.original_filename, new.comment);
END;

CREATE TABLE IF NOT EXISTS playlists (
	id          TEXT PRIMARY KEY,
	username    TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	name        TEXT NOT NULL,
	track_count INTEGER NOT NULL DEFAULT 0,
	updated_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS sessions (
	token      TEXT PRIMARY KEY,
	username   TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS user_stars (
	username     TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	track_sha256 TEXT NOT NULL REFERENCES tracks(sha256) ON DELETE CASCADE,
	starred_at   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	PRIMARY KEY (username, track_sha256)
);

CREATE TABLE IF NOT EXISTS user_play_counts (
	username       TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	track_sha256   TEXT NOT NULL REFERENCES tracks(sha256) ON DELETE CASCADE,
	play_count     INTEGER NOT NULL DEFAULT 0,
	last_played_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	PRIMARY KEY (username, track_sha256)
);

CREATE TABLE IF NOT EXISTS user_hidden_items (
	username   TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	kind       TEXT NOT NULL CHECK (kind IN ('track', 'album', 'artist')),
	item_key   TEXT NOT NULL,
	label      TEXT NOT NULL DEFAULT '',
	sub_label  TEXT NOT NULL DEFAULT '',
	created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	PRIMARY KEY (username, kind, item_key)
);

CREATE TABLE IF NOT EXISTS app_settings (
	key        TEXT PRIMARY KEY,
	value      TEXT NOT NULL,
	updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS track_lyrics (
	track_sha256  TEXT PRIMARY KEY REFERENCES tracks(sha256) ON DELETE CASCADE,
	synced_lyrics TEXT NOT NULL DEFAULT '',
	plain_lyrics  TEXT NOT NULL DEFAULT '',
	instrumental  INTEGER NOT NULL DEFAULT 0,
	source        TEXT NOT NULL DEFAULT 'lrclib',
	status        TEXT NOT NULL DEFAULT 'not_found',
	fetched_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS track_analysis (
	track_sha256 TEXT PRIMARY KEY REFERENCES tracks(sha256) ON DELETE CASCADE,
	rms_db       REAL NOT NULL,
	peak_db      REAL NOT NULL,
	gain_db      REAL NOT NULL,
	eq_low_db    REAL NOT NULL DEFAULT 0,
	eq_high_db   REAL NOT NULL DEFAULT 0,
	version      INTEGER NOT NULL DEFAULT 1,
	analyzed_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS user_radio_favorites (
	username     TEXT NOT NULL REFERENCES users(username) ON DELETE CASCADE,
	station_uuid TEXT NOT NULL,
	name         TEXT NOT NULL,
	stream_url   TEXT NOT NULL,
	homepage     TEXT NOT NULL DEFAULT '',
	favicon      TEXT NOT NULL DEFAULT '',
	country      TEXT NOT NULL DEFAULT '',
	country_code TEXT NOT NULL DEFAULT '',
	tags         TEXT NOT NULL DEFAULT '',
	codec        TEXT NOT NULL DEFAULT '',
	bitrate      INTEGER NOT NULL DEFAULT 0,
	created_at   DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
	PRIMARY KEY (username, station_uuid)
);

CREATE TABLE IF NOT EXISTS sync_peers (
	id                TEXT PRIMARY KEY,
	name              TEXT NOT NULL DEFAULT '',
	base_url          TEXT NOT NULL,
	auth_token        TEXT NOT NULL DEFAULT '',
	last_synced_at    DATETIME,
	last_status       TEXT NOT NULL DEFAULT 'idle',
	synced_count      INTEGER NOT NULL DEFAULT 0,
	total_count       INTEGER NOT NULL DEFAULT 0,
	last_error        TEXT NOT NULL DEFAULT '',
	multiroom_enabled INTEGER NOT NULL DEFAULT 0,
	deletion_mode     TEXT NOT NULL DEFAULT 'hide',
	updated_at        DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS sync_tombstones (
	entity_type      TEXT NOT NULL,
	entity_id        TEXT NOT NULL,
	scope            TEXT NOT NULL DEFAULT '',
	deleted_at       DATETIME NOT NULL,
	deleted_by       TEXT NOT NULL DEFAULT '',
	origin_server_id TEXT NOT NULL DEFAULT '',
	PRIMARY KEY (entity_type, entity_id, scope)
);

CREATE INDEX IF NOT EXISTS idx_tracks_artist ON tracks(artist);
CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album);
CREATE INDEX IF NOT EXISTS idx_tracks_uploaded_by ON tracks(uploaded_by);
CREATE INDEX IF NOT EXISTS idx_tracks_uploaded_at ON tracks(uploaded_at DESC);
CREATE INDEX IF NOT EXISTS idx_playlists_username ON playlists(username);
CREATE INDEX IF NOT EXISTS idx_sessions_username ON sessions(username);
CREATE INDEX IF NOT EXISTS idx_user_stars_username ON user_stars(username);
CREATE INDEX IF NOT EXISTS idx_user_play_counts_user_rank ON user_play_counts(username, play_count DESC, last_played_at DESC);
CREATE INDEX IF NOT EXISTS idx_user_hidden_items_username ON user_hidden_items(username);
CREATE INDEX IF NOT EXISTS idx_user_radio_favorites_username ON user_radio_favorites(username);
CREATE INDEX IF NOT EXISTS idx_sync_tombstones_type ON sync_tombstones(entity_type);
`
	if _, err := s.db.Exec(schema); err != nil {
		return err
	}
	if err := s.ensureColumn("tracks", "last_played_at", "DATETIME"); err != nil {
		return err
	}
	if err := s.ensureColumn("tracks", "album_artist", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	if err := s.ensureColumn("tracks", "comment", "TEXT NOT NULL DEFAULT ''"); err != nil {
		return err
	}
	return s.ensureTracksFTSComment()
}

func (s *Store) ensureTracksFTSComment() error {
	var sqlDef string
	err := s.db.QueryRow(`SELECT sql FROM sqlite_master WHERE type='table' AND name='tracks_fts'`).Scan(&sqlDef)
	if err != nil {
		return err
	}
	if strings.Contains(strings.ToLower(sqlDef), "comment") {
		return nil
	}

	const rebuildSQL = `
DROP TRIGGER IF EXISTS tracks_ai;
DROP TRIGGER IF EXISTS tracks_ad;
DROP TRIGGER IF EXISTS tracks_au;
DROP TABLE IF EXISTS tracks_fts;

CREATE VIRTUAL TABLE tracks_fts USING fts5(
	sha256 UNINDEXED,
	title,
	artist,
	album,
	original_filename,
	comment,
	content='tracks',
	content_rowid='rowid'
);

CREATE TRIGGER tracks_ai AFTER INSERT ON tracks BEGIN
	INSERT INTO tracks_fts(rowid, sha256, title, artist, album, original_filename, comment)
	VALUES (new.rowid, new.sha256, new.title, new.artist, new.album, new.original_filename, new.comment);
END;

CREATE TRIGGER tracks_ad AFTER DELETE ON tracks BEGIN
	INSERT INTO tracks_fts(tracks_fts, rowid, sha256, title, artist, album, original_filename, comment)
	VALUES ('delete', old.rowid, old.sha256, old.title, old.artist, old.album, old.original_filename, old.comment);
END;

CREATE TRIGGER tracks_au AFTER UPDATE ON tracks BEGIN
	INSERT INTO tracks_fts(tracks_fts, rowid, sha256, title, artist, album, original_filename, comment)
	VALUES ('delete', old.rowid, old.sha256, old.title, old.artist, old.album, old.original_filename, old.comment);
	INSERT INTO tracks_fts(rowid, sha256, title, artist, album, original_filename, comment)
	VALUES (new.rowid, new.sha256, new.title, new.artist, new.album, new.original_filename, new.comment);
END;

INSERT INTO tracks_fts(tracks_fts) VALUES('rebuild');
`
	_, err = s.db.Exec(rebuildSQL)
	return err
}

func (s *Store) ensureColumn(table, column, colDef string) error {
	rows, err := s.db.Query(fmt.Sprintf("PRAGMA table_info(%s)", table))
	if err != nil {
		return err
	}
	defer rows.Close()

	for rows.Next() {
		var cid int
		var name, typ string
		var notnull int
		var dflt sql.NullString
		var pk int
		if err := rows.Scan(&cid, &name, &typ, &notnull, &dflt, &pk); err != nil {
			return err
		}
		if name == column {
			return nil
		}
	}
	if err := rows.Err(); err != nil {
		return err
	}
	rows.Close()
	_, err = s.db.Exec(fmt.Sprintf("ALTER TABLE %s ADD COLUMN %s %s", table, column, colDef))
	return err
}

func (s *Store) GetUser(ctx context.Context, username string) (User, error) {
	var u User
	err := s.db.QueryRowContext(ctx,
		`SELECT username, password_hash, created_at FROM users WHERE username = ?`, username,
	).Scan(&u.Username, &u.PasswordHash, &u.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return User{}, ErrNotFound
	}
	if err != nil {
		return User{}, err
	}
	u.HasPassword = u.PasswordHash != ""
	return u, nil
}

func (s *Store) CreateUser(ctx context.Context, username, passwordHash string) (User, error) {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO users(username, password_hash) VALUES (?, ?)`,
		username, passwordHash,
	)
	if err != nil {
		return User{}, err
	}
	return s.GetUser(ctx, username)
}

func (s *Store) UpdateUserPassword(ctx context.Context, username, passwordHash string) error {
	res, err := s.db.ExecContext(ctx,
		`UPDATE users SET password_hash = ? WHERE username = ?`,
		passwordHash, username,
	)
	if err != nil {
		return err
	}
	n, _ := res.RowsAffected()
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (s *Store) CreateSession(ctx context.Context, token, username string) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO sessions(token, username) VALUES (?, ?)`,
		token, username,
	)
	return err
}

func (s *Store) GetSessionUsername(ctx context.Context, token string) (string, error) {
	var username string
	err := s.db.QueryRowContext(ctx,
		`SELECT username FROM sessions WHERE token = ?`, token,
	).Scan(&username)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrNotFound
	}
	return username, err
}

func (s *Store) DeleteSession(ctx context.Context, token string) error {
	_, err := s.db.ExecContext(ctx,
		`DELETE FROM sessions WHERE token = ?`, token,
	)
	return err
}

func (s *Store) DeleteSessionsForUser(ctx context.Context, username string) error {
	_, err := s.db.ExecContext(ctx,
		`DELETE FROM sessions WHERE username = ?`, username,
	)
	return err
}

func (s *Store) GetTrack(ctx context.Context, sha256 string) (Track, error) {
	var t Track
	err := s.db.QueryRowContext(ctx, `
		SELECT sha256, ext, original_filename, title, artist, album, album_artist, comment, track_number, duration_ms, file_size, uploaded_by, uploaded_at
		FROM tracks WHERE sha256 = ?`, sha256,
	).Scan(
		&t.SHA256, &t.Ext, &t.OriginalFilename, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.Comment,
		&t.TrackNumber, &t.DurationMs, &t.FileSize, &t.UploadedBy, &t.UploadedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return Track{}, ErrNotFound
	}
	if err != nil {
		return Track{}, err
	}
	uploaders, err := s.getTrackUploaders(ctx, sha256)
	if err != nil {
		return Track{}, err
	}
	t.Uploaders = uploaders
	return t, nil
}

func (s *Store) InsertTrack(ctx context.Context, t Track) (Track, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Track{}, err
	}
	defer tx.Rollback()

	_, err = tx.ExecContext(ctx, `
		INSERT INTO tracks(sha256, ext, original_filename, title, artist, album, album_artist, comment, track_number, duration_ms, file_size, uploaded_by)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		t.SHA256, t.Ext, t.OriginalFilename, t.Title, t.Artist, t.Album, t.AlbumArtist, t.Comment,
		t.TrackNumber, t.DurationMs, t.FileSize, t.UploadedBy,
	)
	if err != nil {
		return Track{}, err
	}
	_, err = tx.ExecContext(ctx, `
		INSERT OR IGNORE INTO track_uploaders(track_sha256, username) VALUES (?, ?)`,
		t.SHA256, t.UploadedBy,
	)
	if err != nil {
		return Track{}, err
	}
	_, _ = tx.ExecContext(ctx,
		`DELETE FROM sync_tombstones WHERE entity_type = ? AND entity_id = ? AND scope = ''`,
		TombstoneTrack, strings.ToLower(strings.TrimSpace(t.SHA256)),
	)
	if err := tx.Commit(); err != nil {
		return Track{}, err
	}
	return s.GetTrack(ctx, t.SHA256)
}

type TrackMetadataUpdate struct {
	Title       *string `json:"title,omitempty"`
	Artist      *string `json:"artist,omitempty"`
	Album       *string `json:"album,omitempty"`
	AlbumArtist *string `json:"album_artist,omitempty"`
}

// RekeyAndUpdateTrack updates a track's metadata (and optionally re-keys its SHA-256 primary key)
// inside a single SQLite transaction, preserving uploaders, stars, lyrics, and hidden track rules.
func (s *Store) RekeyAndUpdateTrack(ctx context.Context, oldSHA, newSHA string, newFileSize int64, upd TrackMetadataUpdate) (Track, error) {
	oldSHA = strings.ToLower(strings.TrimSpace(oldSHA))
	newSHA = strings.ToLower(strings.TrimSpace(newSHA))
	if oldSHA == "" || newSHA == "" {
		return Track{}, ErrNotFound
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Track{}, err
	}
	defer tx.Rollback()

	var (
		t            Track
		lastPlayedAt sql.NullTime
	)
	err = tx.QueryRowContext(ctx, `
		SELECT sha256, ext, original_filename, title, artist, album, album_artist, comment,
		       track_number, duration_ms, file_size, uploaded_by, uploaded_at, last_played_at
		FROM tracks WHERE sha256 = ?`, oldSHA,
	).Scan(
		&t.SHA256, &t.Ext, &t.OriginalFilename, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.Comment,
		&t.TrackNumber, &t.DurationMs, &t.FileSize, &t.UploadedBy, &t.UploadedAt, &lastPlayedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return Track{}, ErrNotFound
	}
	if err != nil {
		return Track{}, err
	}

	if upd.Title != nil {
		title := strings.TrimSpace(*upd.Title)
		if title == "" {
			return Track{}, fmt.Errorf("title is required")
		}
		t.Title = title
	}
	if upd.Artist != nil {
		artist := strings.TrimSpace(*upd.Artist)
		if artist == "" {
			artist = "Unknown Artist"
		}
		t.Artist = artist
	}
	if upd.Album != nil {
		album := strings.TrimSpace(*upd.Album)
		if album == "" {
			album = "Unknown Album"
		}
		t.Album = album
	}
	if upd.AlbumArtist != nil {
		t.AlbumArtist = strings.TrimSpace(*upd.AlbumArtist)
	}
	if newFileSize > 0 {
		t.FileSize = newFileSize
	}

	if newSHA == oldSHA {
		_, err = tx.ExecContext(ctx, `
			UPDATE tracks SET title = ?, artist = ?, album = ?, album_artist = ?, file_size = ?
			WHERE sha256 = ?`,
			t.Title, t.Artist, t.Album, t.AlbumArtist, t.FileSize, oldSHA,
		)
		if err != nil {
			return Track{}, err
		}
		_, err = tx.ExecContext(ctx, `
			UPDATE user_hidden_items SET label = ?, sub_label = ?
			WHERE kind = 'track' AND item_key = ?`,
			t.Title, t.Artist, oldSHA,
		)
		if err != nil {
			return Track{}, err
		}
	} else {
		var exists int
		err = tx.QueryRowContext(ctx, `SELECT 1 FROM tracks WHERE sha256 = ?`, newSHA).Scan(&exists)
		if err == nil {
			return Track{}, ErrConflict
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return Track{}, err
		}

		// Insert new row first so dependent rows can be moved without triggering ON DELETE CASCADE.
		_, err = tx.ExecContext(ctx, `
			INSERT INTO tracks(sha256, ext, original_filename, title, artist, album, album_artist, comment,
			                   track_number, duration_ms, file_size, uploaded_by, uploaded_at, last_played_at)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			newSHA, t.Ext, t.OriginalFilename, t.Title, t.Artist, t.Album, t.AlbumArtist, t.Comment,
			t.TrackNumber, t.DurationMs, t.FileSize, t.UploadedBy, t.UploadedAt, lastPlayedAt,
		)
		if err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `UPDATE track_uploaders SET track_sha256 = ? WHERE track_sha256 = ?`, newSHA, oldSHA); err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `UPDATE user_stars SET track_sha256 = ? WHERE track_sha256 = ?`, newSHA, oldSHA); err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `UPDATE OR REPLACE user_play_counts SET track_sha256 = ? WHERE track_sha256 = ?`, newSHA, oldSHA); err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `UPDATE track_lyrics SET track_sha256 = ? WHERE track_sha256 = ?`, newSHA, oldSHA); err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `
			UPDATE OR REPLACE user_hidden_items SET item_key = ?, label = ?, sub_label = ?
			WHERE kind = 'track' AND item_key = ?`,
			newSHA, t.Title, t.Artist, oldSHA,
		); err != nil {
			return Track{}, err
		}
		if _, err = tx.ExecContext(ctx, `DELETE FROM tracks WHERE sha256 = ?`, oldSHA); err != nil {
			return Track{}, err
		}
	}

	if err := tx.Commit(); err != nil {
		return Track{}, err
	}
	return s.GetTrack(ctx, newSHA)
}

func (s *Store) AddTrackUploader(ctx context.Context, sha256, username string) (Track, error) {
	_, err := s.db.ExecContext(ctx, `
		INSERT OR IGNORE INTO track_uploaders(track_sha256, username) VALUES (?, ?)`,
		sha256, username,
	)
	if err != nil {
		return Track{}, err
	}
	return s.GetTrack(ctx, sha256)
}

func (s *Store) getTrackUploaders(ctx context.Context, sha256 string) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT username FROM track_uploaders WHERE track_sha256 = ? ORDER BY claimed_at ASC`, sha256)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var uploaders []string
	for rows.Next() {
		var u string
		if err := rows.Scan(&u); err != nil {
			return nil, err
		}
		uploaders = append(uploaders, u)
	}
	return uploaders, rows.Err()
}

type TrackFilter struct {
	Sort          string
	Order         string
	UploadedBy    string
	Artist        string
	Album         string
	HiddenForUser string
	Limit         int
	Offset        int
}

func (s *Store) ListTracks(ctx context.Context, f TrackFilter) ([]Track, error) {
	sortCol := map[string]string{
		"title":        "t.title COLLATE NOCASE",
		"artist":       "t.artist COLLATE NOCASE",
		"album":        "t.album COLLATE NOCASE",
		"track_number": "t.track_number",
		"uploaded_at":  "t.uploaded_at",
	}[f.Sort]
	if sortCol == "" {
		sortCol = "t.uploaded_at"
	}
	order := "DESC"
	if strings.EqualFold(f.Order, "asc") {
		order = "ASC"
	}
	limit := f.Limit
	if limit <= 0 || limit > 500 {
		limit = 200
	}

	var where []string
	var args []any
	if f.UploadedBy != "" {
		where = append(where, `EXISTS (SELECT 1 FROM track_uploaders tu WHERE tu.track_sha256 = t.sha256 AND tu.username = ?)`)
		args = append(args, f.UploadedBy)
	}
	if f.Artist != "" {
		where = append(where, `t.artist = ?`)
		args = append(args, f.Artist)
	}
	if f.Album != "" {
		where = append(where, `t.album = ?`)
		args = append(args, f.Album)
	}
	if f.HiddenForUser != "" {
		clause, hArgs := hiddenTrackPredicate("t", f.HiddenForUser)
		where = append(where, clause)
		args = append(args, hArgs...)
	}

	query := `SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album, t.album_artist, t.comment, t.track_number, t.duration_ms, t.file_size, t.uploaded_by, t.uploaded_at FROM tracks t`
	if len(where) > 0 {
		query += " WHERE " + strings.Join(where, " AND ")
	}
	query += fmt.Sprintf(" ORDER BY %s %s, t.track_number ASC, t.title COLLATE NOCASE ASC LIMIT ? OFFSET ?", sortCol, order)
	args = append(args, limit, f.Offset)

	return s.queryTracks(ctx, query, args...)
}

func (s *Store) queryTracks(ctx context.Context, query string, args ...any) ([]Track, error) {
	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	tracks := []Track{}
	for rows.Next() {
		var t Track
		if err := rows.Scan(
			&t.SHA256, &t.Ext, &t.OriginalFilename, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.Comment,
			&t.TrackNumber, &t.DurationMs, &t.FileSize, &t.UploadedBy, &t.UploadedAt,
		); err != nil {
			return nil, err
		}
		tracks = append(tracks, t)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	for i := range tracks {
		uploaders, err := s.getTrackUploaders(ctx, tracks[i].SHA256)
		if err != nil {
			return nil, err
		}
		tracks[i].Uploaders = uploaders
	}
	return tracks, nil
}

func (s *Store) ListArtists(ctx context.Context) ([]ArtistSummary, error) {
	return s.ListArtistsForUser(ctx, "")
}

func (s *Store) ListArtistsForUser(ctx context.Context, hiddenForUser string) ([]ArtistSummary, error) {
	query := `SELECT t.artist, COUNT(*) AS track_count, COUNT(DISTINCT t.album) AS album_count FROM tracks t`
	var args []any
	if hiddenForUser != "" {
		clause, hArgs := hiddenTrackPredicate("t", hiddenForUser)
		query += ` WHERE ` + clause
		args = append(args, hArgs...)
	}
	query += ` GROUP BY t.artist ORDER BY t.artist COLLATE NOCASE ASC`

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	artists := []ArtistSummary{}
	for rows.Next() {
		var a ArtistSummary
		if err := rows.Scan(&a.Artist, &a.TrackCount, &a.AlbumCount); err != nil {
			return nil, err
		}
		artists = append(artists, a)
	}
	return artists, rows.Err()
}

func (s *Store) ListAlbums(ctx context.Context, artistFilter string) ([]AlbumSummary, error) {
	return s.ListAlbumsForUser(ctx, artistFilter, "")
}

func (s *Store) ListAlbumsForUser(ctx context.Context, artistFilter, hiddenForUser string) ([]AlbumSummary, error) {
	query := `
		SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album, t.album_artist, t.comment,
		       t.track_number, t.duration_ms, t.file_size, t.uploaded_by, t.uploaded_at
		FROM tracks t`
	var where []string
	var args []any
	if artistFilter != "" {
		where = append(where, `t.artist = ?`)
		args = append(args, artistFilter)
	}
	if hiddenForUser != "" {
		clause, hArgs := hiddenTrackPredicate("t", hiddenForUser)
		where = append(where, clause)
		args = append(args, hArgs...)
	}
	if len(where) > 0 {
		query += ` WHERE ` + strings.Join(where, " AND ")
	}
	query += ` ORDER BY t.album COLLATE NOCASE ASC, t.track_number ASC, t.title COLLATE NOCASE ASC`

	tracks, err := s.queryTracks(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	return groupAlbums(tracks), nil
}

// groupAlbums groups tracks by normalized (album, album_artist) so compilations
// and tracks with featured artists stay together in a single AlbumSummary.
func groupAlbums(tracks []Track) []AlbumSummary {
	type bucket struct {
		album       string
		albumArtist string
		artists     map[string]struct{}
		firstArtist string
		tracks      []Track
	}

	buckets := map[string]*bucket{}
	var order []string
	for _, t := range tracks {
		normAlbum := strings.ToLower(strings.TrimSpace(t.Album))
		normAlbumArtist := strings.ToLower(strings.TrimSpace(t.AlbumArtist))
		key := normAlbum + "\x00" + normAlbumArtist

		b, ok := buckets[key]
		if !ok {
			b = &bucket{
				album:       t.Album,
				albumArtist: strings.TrimSpace(t.AlbumArtist),
				artists:     map[string]struct{}{},
				firstArtist: t.Artist,
			}
			buckets[key] = b
			order = append(order, key)
		}
		b.artists[strings.ToLower(strings.TrimSpace(t.Artist))] = struct{}{}
		b.tracks = append(b.tracks, t)
	}

	albums := make([]AlbumSummary, 0, len(order))
	for _, key := range order {
		b := buckets[key]
		sort.Slice(b.tracks, func(i, j int) bool {
			a, c := b.tracks[i], b.tracks[j]
			if a.TrackNumber != c.TrackNumber {
				if a.TrackNumber == 0 {
					return false
				}
				if c.TrackNumber == 0 {
					return true
				}
				return a.TrackNumber < c.TrackNumber
			}
			return strings.ToLower(a.Title) < strings.ToLower(c.Title)
		})

		displayArtist := b.albumArtist
		if displayArtist == "" {
			if len(b.artists) == 1 {
				displayArtist = b.firstArtist
			} else {
				displayArtist = "Various Artists"
			}
		}

		albums = append(albums, AlbumSummary{
			Album:      b.album,
			Artist:     displayArtist,
			TrackCount: len(b.tracks),
			Tracks:     b.tracks,
		})
	}

	sort.Slice(albums, func(i, j int) bool {
		ai, aj := strings.ToLower(albums[i].Album), strings.ToLower(albums[j].Album)
		if ai != aj {
			return ai < aj
		}
		return strings.ToLower(albums[i].Artist) < strings.ToLower(albums[j].Artist)
	})
	return albums
}

// Search performs FTS5 + filtered search across tracks, artists, albums, and user playlists.
func (s *Store) Search(ctx context.Context, username, q, artist, album, uploadedBy string) (SearchResult, error) {
	return s.SearchWithOptions(ctx, username, q, artist, album, uploadedBy, false)
}

// SearchWithOptions performs FTS5 + filtered search with optional inclusion of hidden items.
func (s *Store) SearchWithOptions(ctx context.Context, username, q, artist, album, uploadedBy string, includeHidden bool) (SearchResult, error) {
	res := SearchResult{
		Tracks:    []Track{},
		Artists:   []ArtistSummary{},
		Albums:    []AlbumSummary{},
		Playlists: []PlaylistSummary{},
	}

	var where []string
	var args []any
	joinFTS := false

	if strings.TrimSpace(q) != "" {
		ftsQuery := buildFTSPrefixQuery(q)
		if ftsQuery != "" {
			joinFTS = true
			where = append(where, `tracks_fts MATCH ?`)
			args = append(args, ftsQuery)
		}
	}
	if artist != "" {
		where = append(where, `t.artist LIKE ?`)
		args = append(args, "%"+artist+"%")
	}
	if album != "" {
		where = append(where, `t.album LIKE ?`)
		args = append(args, "%"+album+"%")
	}
	if uploadedBy != "" {
		where = append(where, `EXISTS (SELECT 1 FROM track_uploaders tu WHERE tu.track_sha256 = t.sha256 AND tu.username = ?)`)
		args = append(args, uploadedBy)
	}
	if !includeHidden && username != "" {
		clause, hArgs := hiddenTrackPredicate("t", username)
		where = append(where, clause)
		args = append(args, hArgs...)
	}

	query := `SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album, t.album_artist, t.comment, t.track_number, t.duration_ms, t.file_size, t.uploaded_by, t.uploaded_at FROM tracks t`
	if joinFTS {
		query += ` JOIN tracks_fts ON tracks_fts.rowid = t.rowid`
	}
	if len(where) > 0 {
		query += ` WHERE ` + strings.Join(where, " AND ")
	}
	query += ` ORDER BY t.title COLLATE NOCASE ASC LIMIT 100`

	tracks, err := s.queryTracks(ctx, query, args...)
	if err != nil {
		return res, err
	}
	res.Tracks = tracks

	// Derive matching artists & albums with accurate matched counts from matched tracks
	artistIdx := map[string]int{}
	artistAlbums := map[string]map[string]struct{}{}
	for _, t := range tracks {
		idx, ok := artistIdx[t.Artist]
		if !ok {
			idx = len(res.Artists)
			artistIdx[t.Artist] = idx
			artistAlbums[t.Artist] = map[string]struct{}{}
			res.Artists = append(res.Artists, ArtistSummary{Artist: t.Artist})
		}
		res.Artists[idx].TrackCount++
		artistAlbums[t.Artist][t.Album] = struct{}{}
		res.Artists[idx].AlbumCount = len(artistAlbums[t.Artist])
	}
	res.Albums = groupAlbums(tracks)

	if username != "" {
		playlists, err := s.ListPlaylists(ctx, username, q)
		if err != nil {
			return res, err
		}
		res.Playlists = playlists
	}

	return res, nil
}

func buildFTSPrefixQuery(raw string) string {
	tokens := strings.Fields(raw)
	if len(tokens) == 0 {
		return ""
	}
	parts := make([]string, 0, len(tokens))
	for _, tok := range tokens {
		cleaned := strings.Map(func(r rune) rune {
			if unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_' || r == '-' {
				return r
			}
			return -1
		}, tok)
		if cleaned != "" {
			parts = append(parts, `"`+cleaned+`"*`)
		}
	}
	return strings.Join(parts, " ")
}

func (s *Store) UpsertPlaylistIndex(ctx context.Context, p PlaylistSummary) error {
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO playlists(id, username, name, track_count, updated_at)
		VALUES (?, ?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(id) DO UPDATE SET
			name = excluded.name,
			track_count = excluded.track_count,
			updated_at = CURRENT_TIMESTAMP
		WHERE playlists.username = excluded.username`,
		p.ID, p.Username, p.Name, p.TrackCount,
	)
	return err
}

func (s *Store) DeletePlaylistIndex(ctx context.Context, id, username string) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM playlists WHERE id = ? AND username = ?`, id, username)
	return err
}

func (s *Store) ListPlaylists(ctx context.Context, username, q string) ([]PlaylistSummary, error) {
	query := `SELECT id, username, name, track_count, updated_at FROM playlists WHERE username = ?`
	args := []any{username}
	if strings.TrimSpace(q) != "" {
		query += ` AND name LIKE ?`
		args = append(args, "%"+strings.TrimSpace(q)+"%")
	}
	query += ` ORDER BY updated_at DESC, name COLLATE NOCASE ASC`

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := []PlaylistSummary{}
	for rows.Next() {
		var p PlaylistSummary
		if err := rows.Scan(&p.ID, &p.Username, &p.Name, &p.TrackCount, &p.UpdatedAt); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

// MarkTrackPlayed records the current UTC timestamp as last_played_at for a track.
func (s *Store) MarkTrackPlayed(ctx context.Context, sha256 string) error {
	_, err := s.db.ExecContext(ctx,
		`UPDATE tracks SET last_played_at = CURRENT_TIMESTAMP WHERE sha256 = ?`,
		strings.ToLower(strings.TrimSpace(sha256)),
	)
	return err
}

// RecordUserTrackPlay increments the per-user play count and updates last_played_at.
func (s *Store) RecordUserTrackPlay(ctx context.Context, username, sha256 string) error {
	username = strings.TrimSpace(username)
	sha := strings.ToLower(strings.TrimSpace(sha256))
	if username == "" || sha == "" {
		return nil
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO user_play_counts(username, track_sha256, play_count, last_played_at)
		VALUES (?, ?, 1, CURRENT_TIMESTAMP)
		ON CONFLICT(username, track_sha256) DO UPDATE SET
			play_count = play_count + 1,
			last_played_at = CURRENT_TIMESTAMP`,
		username, sha,
	)
	return err
}

// ListMostPlayedTracks returns tracks played by username ordered by play_count descending,
// excluding tracks hidden by username and tracks with zero plays.
func (s *Store) ListMostPlayedTracks(ctx context.Context, username string, limit int) ([]Track, error) {
	if limit <= 0 {
		limit = 50
	} else if limit > 500 {
		limit = 500
	}
	pred, predArgs := hiddenTrackPredicate("t", username)
	query := fmt.Sprintf(`
		SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album, t.album_artist, t.comment,
		       t.track_number, t.duration_ms, t.file_size, t.uploaded_by, t.uploaded_at,
		       upc.play_count, upc.last_played_at
		FROM tracks t
		JOIN user_play_counts upc ON upc.track_sha256 = t.sha256
		WHERE upc.username = ?
		  AND upc.play_count > 0
		  AND %s
		ORDER BY upc.play_count DESC, upc.last_played_at DESC, t.title COLLATE NOCASE ASC
		LIMIT ?`, pred)
	args := make([]any, 0, 2+len(predArgs))
	args = append(args, username)
	args = append(args, predArgs...)
	args = append(args, limit)

	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	tracks := []Track{}
	for rows.Next() {
		var (
			t            Track
			lastPlayedAt sql.NullTime
		)
		if err := rows.Scan(
			&t.SHA256, &t.Ext, &t.OriginalFilename, &t.Title, &t.Artist, &t.Album, &t.AlbumArtist, &t.Comment,
			&t.TrackNumber, &t.DurationMs, &t.FileSize, &t.UploadedBy, &t.UploadedAt,
			&t.PlayCount, &lastPlayedAt,
		); err != nil {
			return nil, err
		}
		if lastPlayedAt.Valid {
			lp := lastPlayedAt.Time
			t.LastPlayedAt = &lp
		}
		tracks = append(tracks, t)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	for i := range tracks {
		uploaders, err := s.getTrackUploaders(ctx, tracks[i].SHA256)
		if err != nil {
			return nil, err
		}
		tracks[i].Uploaders = uploaders
	}
	return tracks, nil
}

// WipeAllTracks deletes every track from the database and returns the deleted track stubs.
func (s *Store) WipeAllTracks(ctx context.Context) ([]Track, error) {
	return s.deleteTracksWhere(ctx, "", nil)
}

// WipeStaleTracks deletes tracks that were never played (last_played_at IS NULL)
// or not played since olderThan, returning the deleted track stubs.
func (s *Store) WipeStaleTracks(ctx context.Context, olderThan time.Time) ([]Track, error) {
	return s.deleteTracksWhere(
		ctx,
		`last_played_at IS NULL OR last_played_at < ?`,
		[]any{olderThan.UTC().Format("2006-01-02 15:04:05")},
	)
}

// DeleteTracksBySHA256 deletes tracks matching the given SHA-256 hashes and returns the deleted track stubs.
func (s *Store) DeleteTracksBySHA256(ctx context.Context, sha256s []string) ([]Track, error) {
	seen := make(map[string]struct{}, len(sha256s))
	args := make([]any, 0, len(sha256s))
	placeholders := make([]string, 0, len(sha256s))
	for _, raw := range sha256s {
		sha := strings.ToLower(strings.TrimSpace(raw))
		if sha == "" {
			continue
		}
		if _, ok := seen[sha]; ok {
			continue
		}
		seen[sha] = struct{}{}
		args = append(args, sha)
		placeholders = append(placeholders, "?")
	}
	if len(args) == 0 {
		return nil, nil
	}
	return s.deleteTracksWhere(
		ctx,
		`sha256 IN (`+strings.Join(placeholders, ",")+`)`,
		args,
	)
}

// DeleteAlbumTracks deletes all tracks belonging to album (and optionally albumArtist)
// and returns the deleted track stubs.
func (s *Store) DeleteAlbumTracks(ctx context.Context, album, albumArtist string) ([]Track, error) {
	normAlbum := strings.ToLower(strings.TrimSpace(album))
	if normAlbum == "" {
		return nil, nil
	}
	normArtist := strings.ToLower(strings.TrimSpace(albumArtist))
	if normArtist == "" {
		return s.deleteTracksWhere(
			ctx,
			`LOWER(TRIM(album)) = ?`,
			[]any{normAlbum},
		)
	}
	return s.deleteTracksWhere(
		ctx,
		`LOWER(TRIM(album)) = ? AND LOWER(TRIM(album_artist)) = ?`,
		[]any{normAlbum, normArtist},
	)
}

func (s *Store) deleteTracksWhere(ctx context.Context, where string, args []any) ([]Track, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()

	selectQuery := `SELECT sha256, ext FROM tracks`
	deleteQuery := `DELETE FROM tracks`
	if where != "" {
		selectQuery += ` WHERE ` + where
		deleteQuery += ` WHERE ` + where
	}

	rows, err := tx.QueryContext(ctx, selectQuery, args...)
	if err != nil {
		return nil, err
	}
	var deleted []Track
	for rows.Next() {
		var t Track
		if err := rows.Scan(&t.SHA256, &t.Ext); err != nil {
			rows.Close()
			return nil, err
		}
		deleted = append(deleted, t)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()

	if len(deleted) > 0 {
		if _, err := tx.ExecContext(ctx, deleteQuery, args...); err != nil {
			return nil, err
		}
		deletedAt := time.Now().UTC().Format(time.RFC3339Nano)
		for _, t := range deleted {
			_, _ = tx.ExecContext(ctx, `
				INSERT INTO sync_tombstones(entity_type, entity_id, scope, deleted_at, deleted_by, origin_server_id)
				VALUES (?, ?, '', ?, '', '')
				ON CONFLICT(entity_type, entity_id, scope) DO UPDATE SET deleted_at = excluded.deleted_at`,
				TombstoneTrack, strings.ToLower(strings.TrimSpace(t.SHA256)), deletedAt,
			)
		}
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return deleted, nil
}

// SetTrackStar adds or removes a star flag for a track on behalf of username.
func (s *Store) SetTrackStar(ctx context.Context, username, sha256 string, starred bool) error {
	sha := strings.ToLower(strings.TrimSpace(sha256))
	if starred {
		var exists int
		err := s.db.QueryRowContext(ctx, `SELECT 1 FROM tracks WHERE sha256 = ?`, sha).Scan(&exists)
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		if err != nil {
			return err
		}
		_, err = s.db.ExecContext(ctx, `
			INSERT INTO user_stars(username, track_sha256) VALUES (?, ?)
			ON CONFLICT(username, track_sha256) DO UPDATE SET starred_at = CURRENT_TIMESTAMP`,
			username, sha,
		)
		if err == nil {
			_ = s.ClearTombstone(ctx, TombstoneStar, sha, username)
		}
		return err
	}
	_, err := s.db.ExecContext(ctx,
		`DELETE FROM user_stars WHERE username = ? AND track_sha256 = ?`,
		username, sha,
	)
	if err == nil {
		_ = s.RecordTombstone(ctx, SyncTombstone{
			EntityType: TombstoneStar,
			EntityID:   sha,
			Scope:      username,
			DeletedAt:  time.Now().UTC(),
			DeletedBy:  username,
		})
	}
	return err
}

// ListStarredTracks returns all tracks starred by username, most recently starred first.
func (s *Store) ListStarredTracks(ctx context.Context, username string) ([]Track, error) {
	query := `
		SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album, t.album_artist, t.comment,
		       t.track_number, t.duration_ms, t.file_size, t.uploaded_by, t.uploaded_at
		FROM tracks t
		JOIN user_stars us ON us.track_sha256 = t.sha256
		WHERE us.username = ?
		ORDER BY us.starred_at DESC, t.title COLLATE NOCASE ASC`
	return s.queryTracks(ctx, query, username)
}

func hiddenTrackPredicate(alias, username string) (string, []any) {
	pred := fmt.Sprintf(`NOT EXISTS (
		SELECT 1 FROM user_hidden_items uhi
		WHERE uhi.username = ?
		  AND (
			(uhi.kind = 'track' AND uhi.item_key = LOWER(%s.sha256))
			OR (uhi.kind = 'artist' AND uhi.item_key = LOWER(TRIM(%s.artist)))
			OR (uhi.kind = 'album' AND uhi.item_key = LOWER(TRIM(%s.album)) || CHAR(0) || LOWER(TRIM(%s.album_artist)))
		  )
	)`, alias, alias, alias, alias)
	return pred, []any{username}
}

// NormalizeHiddenAlbumKey returns the canonical album rule key matching groupAlbums.
func NormalizeHiddenAlbumKey(album, albumArtist string) string {
	return strings.ToLower(strings.TrimSpace(album)) + "\x00" + strings.ToLower(strings.TrimSpace(albumArtist))
}

// NormalizeHiddenArtistKey returns the canonical artist rule key.
func NormalizeHiddenArtistKey(artist string) string {
	return strings.ToLower(strings.TrimSpace(artist))
}

// NormalizeHiddenItem computes the canonical kind and item_key for a HiddenItem.
func NormalizeHiddenItem(item HiddenItem) (HiddenItem, error) {
	kind := strings.ToLower(strings.TrimSpace(item.Kind))
	item.Kind = kind
	switch kind {
	case "track":
		sha := strings.ToLower(strings.TrimSpace(item.SHA256))
		if sha == "" {
			sha = strings.ToLower(strings.TrimSpace(item.Key))
		}
		if sha == "" {
			return HiddenItem{}, fmt.Errorf("sha256 is required for track hidden item")
		}
		item.SHA256 = sha
		item.Key = sha
		item.Album = ""
		item.AlbumArtist = ""
		item.Artist = ""
	case "album":
		album := strings.TrimSpace(item.Album)
		albumArtist := strings.TrimSpace(item.AlbumArtist)
		if album == "" && strings.Contains(item.Key, "\x00") {
			parts := strings.SplitN(item.Key, "\x00", 2)
			album = strings.TrimSpace(parts[0])
			albumArtist = strings.TrimSpace(parts[1])
		}
		if album == "" {
			return HiddenItem{}, fmt.Errorf("album is required for album hidden item")
		}
		item.Album = album
		item.AlbumArtist = albumArtist
		item.Key = NormalizeHiddenAlbumKey(album, albumArtist)
		item.SHA256 = ""
		item.Artist = ""
		if strings.TrimSpace(item.Label) == "" {
			item.Label = album
		}
		if strings.TrimSpace(item.SubLabel) == "" && albumArtist != "" {
			item.SubLabel = albumArtist
		}
	case "artist":
		artist := strings.TrimSpace(item.Artist)
		if artist == "" {
			artist = strings.TrimSpace(item.Key)
		}
		if artist == "" {
			return HiddenItem{}, fmt.Errorf("artist is required for artist hidden item")
		}
		item.Artist = artist
		item.Key = NormalizeHiddenArtistKey(artist)
		item.SHA256 = ""
		item.Album = ""
		item.AlbumArtist = ""
		if strings.TrimSpace(item.Label) == "" {
			item.Label = artist
		}
	default:
		return HiddenItem{}, fmt.Errorf("invalid hidden item kind %q (must be track, album, or artist)", item.Kind)
	}
	return item, nil
}

func hydrateHiddenItemFields(item *HiddenItem) {
	switch item.Kind {
	case "track":
		item.SHA256 = item.Key
	case "album":
		if item.Label != "" {
			item.Album = item.Label
		}
		if item.SubLabel != "" {
			item.AlbumArtist = item.SubLabel
		}
		if item.Album == "" {
			parts := strings.SplitN(item.Key, "\x00", 2)
			item.Album = parts[0]
			if len(parts) > 1 {
				item.AlbumArtist = parts[1]
			}
		}
		// Ensure album_artist reflects the exact key if sub_label was a display name like "Various Artists".
		if parts := strings.SplitN(item.Key, "\x00", 2); len(parts) == 2 {
			if strings.ToLower(strings.TrimSpace(item.AlbumArtist)) != parts[1] {
				item.AlbumArtist = parts[1]
			}
		}
	case "artist":
		if item.Label != "" {
			item.Artist = item.Label
		} else {
			item.Artist = item.Key
		}
	}
}

// ListHiddenItems returns all hidden item rules for username.
func (s *Store) ListHiddenItems(ctx context.Context, username string) ([]HiddenItem, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT kind, item_key, label, sub_label, created_at
		FROM user_hidden_items
		WHERE username = ?
		ORDER BY kind ASC, created_at DESC, label COLLATE NOCASE ASC`,
		username,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	items := []HiddenItem{}
	for rows.Next() {
		var it HiddenItem
		if err := rows.Scan(&it.Kind, &it.Key, &it.Label, &it.SubLabel, &it.CreatedAt); err != nil {
			return nil, err
		}
		hydrateHiddenItemFields(&it)
		items = append(items, it)
	}
	return items, rows.Err()
}

// AddHiddenItem inserts or updates a hidden item rule for username.
func (s *Store) AddHiddenItem(ctx context.Context, username string, raw HiddenItem) (HiddenItem, error) {
	it, err := NormalizeHiddenItem(raw)
	if err != nil {
		return HiddenItem{}, err
	}
	if it.Kind == "track" {
		var title, artist string
		err := s.db.QueryRowContext(ctx, `SELECT title, artist FROM tracks WHERE sha256 = ?`, it.Key).Scan(&title, &artist)
		if errors.Is(err, sql.ErrNoRows) {
			return HiddenItem{}, ErrNotFound
		}
		if err != nil {
			return HiddenItem{}, err
		}
		if strings.TrimSpace(it.Label) == "" {
			it.Label = title
		}
		if strings.TrimSpace(it.SubLabel) == "" {
			it.SubLabel = artist
		}
	}

	_, err = s.db.ExecContext(ctx, `
		INSERT INTO user_hidden_items(username, kind, item_key, label, sub_label, created_at)
		VALUES (?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(username, kind, item_key) DO UPDATE SET
			label      = excluded.label,
			sub_label  = excluded.sub_label,
			created_at = CURRENT_TIMESTAMP`,
		username, it.Kind, it.Key, strings.TrimSpace(it.Label), strings.TrimSpace(it.SubLabel),
	)
	if err != nil {
		return HiddenItem{}, err
	}
	_ = s.ClearTombstone(ctx, TombstoneHidden, it.Kind+":"+it.Key, username)

	var stored HiddenItem
	err = s.db.QueryRowContext(ctx, `
		SELECT kind, item_key, label, sub_label, created_at
		FROM user_hidden_items
		WHERE username = ? AND kind = ? AND item_key = ?`,
		username, it.Kind, it.Key,
	).Scan(&stored.Kind, &stored.Key, &stored.Label, &stored.SubLabel, &stored.CreatedAt)
	if err != nil {
		return HiddenItem{}, err
	}
	hydrateHiddenItemFields(&stored)
	return stored, nil
}

// DeleteHiddenItem removes a hidden item rule for username.
func (s *Store) DeleteHiddenItem(ctx context.Context, username string, raw HiddenItem) (bool, error) {
	it, err := NormalizeHiddenItem(raw)
	if err != nil {
		return false, err
	}
	res, err := s.db.ExecContext(ctx,
		`DELETE FROM user_hidden_items WHERE username = ? AND kind = ? AND item_key = ?`,
		username, it.Kind, it.Key,
	)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	if n > 0 {
		_ = s.RecordTombstone(ctx, SyncTombstone{
			EntityType: TombstoneHidden,
			EntityID:   it.Kind + ":" + it.Key,
			Scope:      username,
			DeletedAt:  time.Now().UTC(),
			DeletedBy:  username,
		})
	}
	return n > 0, nil
}

// GetSetting retrieves a persisted application setting by key.
func (s *Store) GetSetting(ctx context.Context, key string) (string, bool, error) {
	var val string
	err := s.db.QueryRowContext(ctx, `SELECT value FROM app_settings WHERE key = ?`, key).Scan(&val)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	return val, true, nil
}

// SetSetting persists an application setting key/value pair.
func (s *Store) SetSetting(ctx context.Context, key, value string) error {
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO app_settings(key, value, updated_at) VALUES (?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(key) DO UPDATE SET
			value = excluded.value,
			updated_at = CURRENT_TIMESTAMP`,
		key, value,
	)
	return err
}

// GetTrackLyrics retrieves cached lyrics for a track SHA-256, or ErrNotFound if absent.
func (s *Store) GetTrackLyrics(ctx context.Context, sha256 string) (TrackLyrics, error) {
	sha := strings.ToLower(strings.TrimSpace(sha256))
	var l TrackLyrics
	var instrumentalInt int
	err := s.db.QueryRowContext(ctx, `
		SELECT track_sha256, synced_lyrics, plain_lyrics, instrumental, source, status, fetched_at
		FROM track_lyrics WHERE track_sha256 = ?`, sha,
	).Scan(&l.TrackSHA256, &l.SyncedLyrics, &l.PlainLyrics, &instrumentalInt, &l.Source, &l.Status, &l.FetchedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return TrackLyrics{}, ErrNotFound
	}
	if err != nil {
		return TrackLyrics{}, err
	}
	l.Instrumental = instrumentalInt != 0
	return l, nil
}

// UpsertTrackLyrics inserts or updates cached lyrics for a track.
func (s *Store) UpsertTrackLyrics(ctx context.Context, l TrackLyrics) error {
	sha := strings.ToLower(strings.TrimSpace(l.TrackSHA256))
	instrumentalInt := 0
	if l.Instrumental {
		instrumentalInt = 1
	}
	source := strings.TrimSpace(l.Source)
	if source == "" {
		source = "lrclib"
	}
	status := strings.TrimSpace(l.Status)
	if status == "" {
		status = "not_found"
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO track_lyrics(track_sha256, synced_lyrics, plain_lyrics, instrumental, source, status, fetched_at)
		VALUES (?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(track_sha256) DO UPDATE SET
			synced_lyrics = excluded.synced_lyrics,
			plain_lyrics  = excluded.plain_lyrics,
			instrumental  = excluded.instrumental,
			source        = excluded.source,
			status        = excluded.status,
			fetched_at    = CURRENT_TIMESTAMP`,
		sha, l.SyncedLyrics, l.PlainLyrics, instrumentalInt, source, status,
	)
	return err
}

// ListRadioFavorites returns all internet radio stations favourited by username, most recently added first.
func (s *Store) ListRadioFavorites(ctx context.Context, username string) ([]RadioStation, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT station_uuid, name, stream_url, homepage, favicon, country, country_code, tags, codec, bitrate, created_at
		FROM user_radio_favorites
		WHERE username = ?
		ORDER BY created_at DESC, name COLLATE NOCASE ASC`,
		username,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	favorites := []RadioStation{}
	for rows.Next() {
		var st RadioStation
		if err := rows.Scan(
			&st.StationUUID, &st.Name, &st.StreamURL, &st.Homepage, &st.Favicon,
			&st.Country, &st.CountryCode, &st.Tags, &st.Codec, &st.Bitrate, &st.CreatedAt,
		); err != nil {
			return nil, err
		}
		favorites = append(favorites, st)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return favorites, nil
}

// UpsertRadioFavorite inserts or updates a favourited radio station for username.
func (s *Store) UpsertRadioFavorite(ctx context.Context, username string, st RadioStation) error {
	uuid := strings.TrimSpace(st.StationUUID)
	name := strings.TrimSpace(st.Name)
	streamURL := strings.TrimSpace(st.StreamURL)
	if uuid == "" || name == "" || streamURL == "" {
		return fmt.Errorf("station_uuid, name, and stream_url are required")
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO user_radio_favorites(
			username, station_uuid, name, stream_url, homepage, favicon,
			country, country_code, tags, codec, bitrate
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(username, station_uuid) DO UPDATE SET
			name         = excluded.name,
			stream_url   = excluded.stream_url,
			homepage     = excluded.homepage,
			favicon      = excluded.favicon,
			country      = excluded.country,
			country_code = excluded.country_code,
			tags         = excluded.tags,
			codec        = excluded.codec,
			bitrate      = excluded.bitrate`,
		username,
		uuid,
		name,
		streamURL,
		strings.TrimSpace(st.Homepage),
		strings.TrimSpace(st.Favicon),
		strings.TrimSpace(st.Country),
		strings.ToUpper(strings.TrimSpace(st.CountryCode)),
		strings.TrimSpace(st.Tags),
		strings.TrimSpace(st.Codec),
		st.Bitrate,
	)
	if err == nil {
		_ = s.ClearTombstone(ctx, TombstoneRadioFavorite, uuid, username)
	}
	return err
}

// DeleteRadioFavorite removes a station from username's radio favourites.
func (s *Store) DeleteRadioFavorite(ctx context.Context, username, stationUUID string) (bool, error) {
	uuid := strings.TrimSpace(stationUUID)
	res, err := s.db.ExecContext(ctx,
		`DELETE FROM user_radio_favorites WHERE username = ? AND station_uuid = ?`,
		username, uuid,
	)
	if err != nil {
		return false, err
	}
	n, _ := res.RowsAffected()
	if n > 0 {
		_ = s.RecordTombstone(ctx, SyncTombstone{
			EntityType: TombstoneRadioFavorite,
			EntityID:   uuid,
			Scope:      username,
			DeletedAt:  time.Now().UTC(),
			DeletedBy:  username,
		})
	}
	return n > 0, nil
}

// GetRadioFavorite returns a single favourited radio station for username, or ErrNotFound.
func (s *Store) GetRadioFavorite(ctx context.Context, username, stationUUID string) (RadioStation, error) {
	uuid := strings.TrimSpace(stationUUID)
	var st RadioStation
	err := s.db.QueryRowContext(ctx, `
		SELECT station_uuid, name, stream_url, homepage, favicon, country, country_code, tags, codec, bitrate, created_at
		FROM user_radio_favorites
		WHERE username = ? AND station_uuid = ?`,
		username, uuid,
	).Scan(
		&st.StationUUID, &st.Name, &st.StreamURL, &st.Homepage, &st.Favicon,
		&st.Country, &st.CountryCode, &st.Tags, &st.Codec, &st.Bitrate, &st.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return RadioStation{}, ErrNotFound
	}
	if err != nil {
		return RadioStation{}, err
	}
	return st, nil
}

// FindRadioFavoriteByUUID returns any saved favourite radio station matching stationUUID across users.
func (s *Store) FindRadioFavoriteByUUID(ctx context.Context, stationUUID string) (RadioStation, error) {
	uuid := strings.TrimSpace(stationUUID)
	var st RadioStation
	err := s.db.QueryRowContext(ctx, `
		SELECT station_uuid, name, stream_url, homepage, favicon, country, country_code, tags, codec, bitrate, created_at
		FROM user_radio_favorites
		WHERE station_uuid = ?
		LIMIT 1`,
		uuid,
	).Scan(
		&st.StationUUID, &st.Name, &st.StreamURL, &st.Homepage, &st.Favicon,
		&st.Country, &st.CountryCode, &st.Tags, &st.Codec, &st.Bitrate, &st.CreatedAt,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return RadioStation{}, ErrNotFound
	}
	if err != nil {
		return RadioStation{}, err
	}
	return st, nil
}

// UpsertTrackAnalysis saves whole-track audio analysis parameters for a track.
func (s *Store) UpsertTrackAnalysis(ctx context.Context, a TrackAnalysis) error {
	if a.Version <= 0 {
		a.Version = 1
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO track_analysis (track_sha256, rms_db, peak_db, gain_db, eq_low_db, eq_high_db, version, analyzed_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, CURRENT_TIMESTAMP)
		ON CONFLICT(track_sha256) DO UPDATE SET
			rms_db      = excluded.rms_db,
			peak_db     = excluded.peak_db,
			gain_db     = excluded.gain_db,
			eq_low_db   = excluded.eq_low_db,
			eq_high_db  = excluded.eq_high_db,
			version     = excluded.version,
			analyzed_at = CURRENT_TIMESTAMP`,
		a.TrackSHA256, a.RMSDB, a.PeakDB, a.GainDB, a.EQLowDB, a.EQHighDB, a.Version,
	)
	return err
}

// GetTrackAnalysis fetches stored whole-track analysis parameters for trackSHA256.
func (s *Store) GetTrackAnalysis(ctx context.Context, trackSHA256 string) (TrackAnalysis, error) {
	var a TrackAnalysis
	err := s.db.QueryRowContext(ctx, `
		SELECT track_sha256, rms_db, peak_db, gain_db, eq_low_db, eq_high_db, version, analyzed_at
		FROM track_analysis
		WHERE track_sha256 = ?`,
		trackSHA256,
	).Scan(&a.TrackSHA256, &a.RMSDB, &a.PeakDB, &a.GainDB, &a.EQLowDB, &a.EQHighDB, &a.Version, &a.AnalyzedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return TrackAnalysis{}, ErrNotFound
	}
	if err != nil {
		return TrackAnalysis{}, err
	}
	return a, nil
}

// ListUnanalyzedTracks returns tracks that do not yet have analysis at >= minVersion.
func (s *Store) ListUnanalyzedTracks(ctx context.Context, minVersion int) ([]Track, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT t.sha256, t.ext, t.original_filename, t.title, t.artist, t.album,
		       t.album_artist, t.comment, t.track_number, t.duration_ms, t.file_size,
		       t.uploaded_by, t.uploaded_at, t.last_played_at
		FROM tracks t
		LEFT JOIN track_analysis a ON a.track_sha256 = t.sha256
		WHERE a.track_sha256 IS NULL OR a.version < ?
		ORDER BY t.uploaded_at DESC`,
		minVersion,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var out []Track
	for rows.Next() {
		var tr Track
		var lastPlayed sql.NullTime
		if err := rows.Scan(
			&tr.SHA256, &tr.Ext, &tr.OriginalFilename, &tr.Title, &tr.Artist, &tr.Album,
			&tr.AlbumArtist, &tr.Comment, &tr.TrackNumber, &tr.DurationMs, &tr.FileSize,
			&tr.UploadedBy, &tr.UploadedAt, &lastPlayed,
		); err != nil {
			return nil, err
		}
		if lastPlayed.Valid {
			t := lastPlayed.Time
			tr.LastPlayedAt = &t
		}
		out = append(out, tr)
	}
	return out, rows.Err()
}

// GetTrackAnalysisStats returns total tracks and how many have analysis at >= minVersion.
func (s *Store) GetTrackAnalysisStats(ctx context.Context, minVersion int) (TrackAnalysisStats, error) {
	var stats TrackAnalysisStats
	err := s.db.QueryRowContext(ctx, `
		SELECT
			(SELECT COUNT(*) FROM tracks),
			(SELECT COUNT(*) FROM track_analysis a INNER JOIN tracks t ON t.sha256 = a.track_sha256 WHERE a.version >= ?)`,
		minVersion,
	).Scan(&stats.TotalTracks, &stats.AnalyzedTracks)
	return stats, err
}
