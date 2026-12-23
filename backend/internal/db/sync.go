package db

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

// Tombstone entity types recorded for server-to-server sync.
const (
	TombstoneTrack         = "track"
	TombstonePlaylist      = "playlist"
	TombstoneStar          = "star"
	TombstoneHidden        = "hidden"
	TombstoneRadioFavorite = "radio_favorite"
)

// Deletion policy modes when a track has a tombstone on the source server.
const (
	DeletionModeHide   = "hide"
	DeletionModeSkip   = "skip"
	DeletionModeDelete = "delete"
)

// SyncPeer represents a paired remote DropDeck server instance.
type SyncPeer struct {
	ID               string     `json:"id"`
	Name             string     `json:"name"`
	BaseURL          string     `json:"base_url"`
	AuthToken        string     `json:"-"`
	LastSyncedAt     *time.Time `json:"last_synced_at,omitempty"`
	LastStatus       string     `json:"last_status"`
	SyncedCount      int        `json:"synced_count"`
	TotalCount       int        `json:"total_count"`
	LastError        string     `json:"last_error,omitempty"`
	MultiRoomEnabled bool       `json:"multiroom_enabled"`
	DeletionMode     string     `json:"deletion_mode"`
	UpdatedAt        time.Time  `json:"updated_at"`
}

// SyncTombstone records a deleted entity so future syncs do not re-import it.
type SyncTombstone struct {
	EntityType     string    `json:"entity_type"`
	EntityID       string    `json:"entity_id"`
	Scope          string    `json:"scope"`
	DeletedAt      time.Time `json:"deleted_at"`
	DeletedBy      string    `json:"deleted_by,omitempty"`
	OriginServerID string    `json:"origin_server_id,omitempty"`
}

func normalizeDeletionMode(mode string) string {
	switch strings.ToLower(strings.TrimSpace(mode)) {
	case DeletionModeSkip:
		return DeletionModeSkip
	case DeletionModeDelete:
		return DeletionModeDelete
	default:
		return DeletionModeHide
	}
}

func (s *Store) UpsertSyncPeer(ctx context.Context, peer SyncPeer) (SyncPeer, error) {
	peer.ID = strings.TrimSpace(peer.ID)
	peer.BaseURL = strings.TrimRight(strings.TrimSpace(peer.BaseURL), "/")
	peer.Name = strings.TrimSpace(peer.Name)
	peer.DeletionMode = normalizeDeletionMode(peer.DeletionMode)
	if peer.LastStatus == "" {
		peer.LastStatus = "idle"
	}
	now := time.Now().UTC()
	peer.UpdatedAt = now

	multi := 0
	if peer.MultiRoomEnabled {
		multi = 1
	}

	var lastSynced any
	if peer.LastSyncedAt != nil {
		lastSynced = peer.LastSyncedAt.UTC().Format(time.RFC3339Nano)
	}

	_, err := s.db.ExecContext(ctx, `
		INSERT INTO sync_peers (
			id, name, base_url, auth_token, last_synced_at, last_status,
			synced_count, total_count, last_error, multiroom_enabled, deletion_mode, updated_at
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(id) DO UPDATE SET
			name = excluded.name,
			base_url = excluded.base_url,
			auth_token = CASE WHEN excluded.auth_token != '' THEN excluded.auth_token ELSE sync_peers.auth_token END,
			last_synced_at = COALESCE(excluded.last_synced_at, sync_peers.last_synced_at),
			last_status = excluded.last_status,
			synced_count = excluded.synced_count,
			total_count = excluded.total_count,
			last_error = excluded.last_error,
			multiroom_enabled = excluded.multiroom_enabled,
			deletion_mode = excluded.deletion_mode,
			updated_at = excluded.updated_at`,
		peer.ID, peer.Name, peer.BaseURL, peer.AuthToken, lastSynced, peer.LastStatus,
		peer.SyncedCount, peer.TotalCount, peer.LastError, multi, peer.DeletionMode,
		now.Format(time.RFC3339Nano),
	)
	if err != nil {
		return SyncPeer{}, err
	}
	return s.GetSyncPeer(ctx, peer.ID)
}

func (s *Store) GetSyncPeer(ctx context.Context, id string) (SyncPeer, error) {
	id = strings.TrimSpace(id)
	var (
		p            SyncPeer
		lastSynced   sql.NullString
		updatedAtRaw string
		multi        int
	)
	err := s.db.QueryRowContext(ctx, `
		SELECT id, name, base_url, auth_token, last_synced_at, last_status,
		       synced_count, total_count, last_error, multiroom_enabled, deletion_mode, updated_at
		FROM sync_peers
		WHERE id = ?`,
		id,
	).Scan(
		&p.ID, &p.Name, &p.BaseURL, &p.AuthToken, &lastSynced, &p.LastStatus,
		&p.SyncedCount, &p.TotalCount, &p.LastError, &multi, &p.DeletionMode, &updatedAtRaw,
	)
	if errors.Is(err, sql.ErrNoRows) {
		return SyncPeer{}, ErrNotFound
	}
	if err != nil {
		return SyncPeer{}, err
	}
	p.MultiRoomEnabled = multi != 0
	p.DeletionMode = normalizeDeletionMode(p.DeletionMode)
	if lastSynced.Valid && lastSynced.String != "" {
		if t, err := parseSQLiteTime(lastSynced.String); err == nil {
			p.LastSyncedAt = &t
		}
	}
	if t, err := parseSQLiteTime(updatedAtRaw); err == nil {
		p.UpdatedAt = t
	}
	return p, nil
}

func (s *Store) ListSyncPeers(ctx context.Context) ([]SyncPeer, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, name, base_url, auth_token, last_synced_at, last_status,
		       synced_count, total_count, last_error, multiroom_enabled, deletion_mode, updated_at
		FROM sync_peers
		ORDER BY name ASC, base_url ASC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	peers := make([]SyncPeer, 0)
	for rows.Next() {
		var (
			p            SyncPeer
			lastSynced   sql.NullString
			updatedAtRaw string
			multi        int
		)
		if err := rows.Scan(
			&p.ID, &p.Name, &p.BaseURL, &p.AuthToken, &lastSynced, &p.LastStatus,
			&p.SyncedCount, &p.TotalCount, &p.LastError, &multi, &p.DeletionMode, &updatedAtRaw,
		); err != nil {
			return nil, err
		}
		p.MultiRoomEnabled = multi != 0
		p.DeletionMode = normalizeDeletionMode(p.DeletionMode)
		if lastSynced.Valid && lastSynced.String != "" {
			if t, err := parseSQLiteTime(lastSynced.String); err == nil {
				p.LastSyncedAt = &t
			}
		}
		if t, err := parseSQLiteTime(updatedAtRaw); err == nil {
			p.UpdatedAt = t
		}
		peers = append(peers, p)
	}
	return peers, rows.Err()
}

func (s *Store) DeleteSyncPeer(ctx context.Context, id string) (bool, error) {
	res, err := s.db.ExecContext(ctx, `DELETE FROM sync_peers WHERE id = ?`, strings.TrimSpace(id))
	if err != nil {
		return false, err
	}
	n, err := res.RowsAffected()
	return n > 0, err
}

func (s *Store) SetSyncPeerMultiRoom(ctx context.Context, id string, enabled bool) error {
	val := 0
	if enabled {
		val = 1
	}
	res, err := s.db.ExecContext(ctx,
		`UPDATE sync_peers SET multiroom_enabled = ?, updated_at = ? WHERE id = ?`,
		val, time.Now().UTC().Format(time.RFC3339Nano), strings.TrimSpace(id),
	)
	if err != nil {
		return err
	}
	n, err := res.RowsAffected()
	if err != nil {
		return err
	}
	if n == 0 {
		return ErrNotFound
	}
	return nil
}

func (s *Store) RecordTombstone(ctx context.Context, t SyncTombstone) error {
	entityType := strings.ToLower(strings.TrimSpace(t.EntityType))
	entityID := strings.TrimSpace(t.EntityID)
	if entityType == TombstoneTrack || entityType == TombstoneStar {
		entityID = strings.ToLower(entityID)
	}
	if entityType == "" || entityID == "" {
		return nil
	}
	scope := strings.TrimSpace(t.Scope)
	deletedAt := t.DeletedAt.UTC()
	if deletedAt.IsZero() {
		deletedAt = time.Now().UTC()
	}

	_, err := s.db.ExecContext(ctx, `
		INSERT INTO sync_tombstones (entity_type, entity_id, scope, deleted_at, deleted_by, origin_server_id)
		VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT(entity_type, entity_id, scope) DO UPDATE SET
			deleted_at = CASE WHEN excluded.deleted_at > sync_tombstones.deleted_at THEN excluded.deleted_at ELSE sync_tombstones.deleted_at END,
			deleted_by = CASE WHEN excluded.deleted_at >= sync_tombstones.deleted_at THEN excluded.deleted_by ELSE sync_tombstones.deleted_by END,
			origin_server_id = CASE WHEN excluded.deleted_at >= sync_tombstones.deleted_at THEN excluded.origin_server_id ELSE sync_tombstones.origin_server_id END`,
		entityType, entityID, scope, deletedAt.Format(time.RFC3339Nano), strings.TrimSpace(t.DeletedBy), strings.TrimSpace(t.OriginServerID),
	)
	return err
}

func (s *Store) ClearTombstone(ctx context.Context, entityType, entityID, scope string) error {
	entityType = strings.ToLower(strings.TrimSpace(entityType))
	entityID = strings.TrimSpace(entityID)
	if entityType == TombstoneTrack || entityType == TombstoneStar {
		entityID = strings.ToLower(entityID)
	}
	_, err := s.db.ExecContext(ctx,
		`DELETE FROM sync_tombstones WHERE entity_type = ? AND entity_id = ? AND scope = ?`,
		entityType, entityID, strings.TrimSpace(scope),
	)
	return err
}

func (s *Store) ListTombstones(ctx context.Context, entityType string) ([]SyncTombstone, error) {
	var (
		rows *sql.Rows
		err  error
	)
	entityType = strings.ToLower(strings.TrimSpace(entityType))
	if entityType == "" {
		rows, err = s.db.QueryContext(ctx, `
			SELECT entity_type, entity_id, scope, deleted_at, deleted_by, origin_server_id
			FROM sync_tombstones
			ORDER BY deleted_at ASC`)
	} else {
		rows, err = s.db.QueryContext(ctx, `
			SELECT entity_type, entity_id, scope, deleted_at, deleted_by, origin_server_id
			FROM sync_tombstones
			WHERE entity_type = ?
			ORDER BY deleted_at ASC`,
			entityType,
		)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := make([]SyncTombstone, 0)
	for rows.Next() {
		var (
			t          SyncTombstone
			deletedRaw string
		)
		if err := rows.Scan(&t.EntityType, &t.EntityID, &t.Scope, &deletedRaw, &t.DeletedBy, &t.OriginServerID); err != nil {
			return nil, err
		}
		if parsed, err := parseSQLiteTime(deletedRaw); err == nil {
			t.DeletedAt = parsed
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

func (s *Store) ListAllTrackAnalysis(ctx context.Context) ([]TrackAnalysis, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT track_sha256, rms_db, peak_db, gain_db, eq_low_db, eq_high_db, version, analyzed_at
		FROM track_analysis`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := make([]TrackAnalysis, 0)
	for rows.Next() {
		var a TrackAnalysis
		if err := rows.Scan(&a.TrackSHA256, &a.RMSDB, &a.PeakDB, &a.GainDB, &a.EQLowDB, &a.EQHighDB, &a.Version, &a.AnalyzedAt); err != nil {
			return nil, err
		}
		out = append(out, a)
	}
	return out, rows.Err()
}

func parseSQLiteTime(raw string) (time.Time, error) {
	raw = strings.TrimSpace(raw)
	layouts := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02 15:04:05.999999999Z07:00",
		"2006-01-02 15:04:05",
	}
	for _, layout := range layouts {
		if t, err := time.Parse(layout, raw); err == nil {
			return t.UTC(), nil
		}
	}
	return time.Time{}, errors.New("invalid sqlite timestamp: " + raw)
}
