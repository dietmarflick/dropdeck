package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/cd"
	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/discovery"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/lyrics"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
	"github.com/dropdeck/backend/internal/radio"
	"github.com/dropdeck/backend/internal/server"
	ddsync "github.com/dropdeck/backend/internal/sync"
	"github.com/dropdeck/backend/internal/ws"
)

func main() {
	cfg := config.Load()

	if err := os.MkdirAll(cfg.DataDir, 0o755); err != nil {
		log.Fatalf("create data dir: %v", err)
	}

	store, err := db.Open(cfg.DBPath())
	if err != nil {
		log.Fatalf("open db: %v", err)
	}
	defer store.Close()

	authSvc := auth.NewService(store, cfg.UsersDir())
	libSvc, err := library.NewService(store, cfg.TracksDir(), cfg.CoversDir())
	if err != nil {
		log.Fatalf("init library: %v", err)
	}
	libSvc.SetFFmpegPath(cfg.FFmpegPath)
	player.SetFFmpegPath(cfg.FFmpegPath)
	plSvc := playlist.NewService(store, cfg.UsersDir())
	if err := plSvc.SyncAllFromDisk(context.Background()); err != nil {
		log.Printf("warning: failed to sync playlists from disk: %v", err)
	}

	if cfg.WipeLibrary || cfg.WipeStale {
		ctx := context.Background()
		var (
			deleted []db.Track
			mode    string
		)
		if cfg.WipeLibrary {
			mode = "full library"
			deleted, err = store.WipeAllTracks(ctx)
		} else {
			mode = "unplayed or >30d stale tracks"
			deleted, err = store.WipeStaleTracks(ctx, time.Now().UTC().AddDate(0, 0, -30))
		}
		if err != nil {
			log.Fatalf("wipe %s: %v", mode, err)
		}
		removedSHAs := make(map[string]struct{}, len(deleted))
		for _, t := range deleted {
			removedSHAs[t.SHA256] = struct{}{}
			if err := libSvc.DeleteTrackFiles(t.SHA256, t.Ext); err != nil {
				log.Printf("warning: delete track files %s: %v", t.SHA256, err)
			}
		}
		if err := plSvc.PruneMissingTracks(ctx, removedSHAs); err != nil {
			log.Printf("warning: prune playlists: %v", err)
		}
		log.Printf("DropDeck wipe (%s) complete: removed %d track(s)", mode, len(deleted))
		return
	}

	var lyricsSvc *lyrics.Service
	if cfg.LyricsEnabled {
		lyricsSvc = lyrics.NewService(store, cfg.LyricsAPIBaseURL, libSvc.TrackFilePath, nil)
		defer lyricsSvc.Close()
	}

	analyzerSvc := player.NewAnalyzerService(store, libSvc.TrackFilePath)
	defer analyzerSvc.Close()
	libSvc.SetOnTrackCreated(func(t db.Track) {
		if lyricsSvc != nil {
			lyricsSvc.EnqueueTrack(t)
		}
		analyzerSvc.EnqueueTrack(t)
	})
	analyzerSvc.StartBackfill(15 * time.Second)

	var (
		audioBackend player.AudioBackend
		audioMode    = "hardware"
	)
	if cfg.NoopPlayer {
		audioBackend = player.NewNoopBackend()
		audioMode = "noop"
	} else {
		beepBackend, err := player.NewBeepBackend(cfg.SampleRate, cfg.ALSADevice, cfg.ALSAMixer)
		if err != nil {
			log.Printf("audio hardware unavailable (%v), falling back to noop player", err)
			audioBackend = player.NewNoopBackend()
			audioMode = "noop"
		} else {
			audioBackend = beepBackend
		}
	}

	pm := player.NewManager(audioBackend, func(t db.Track) string {
		if strings.HasPrefix(t.SHA256, "cd:") {
			return "cdda://" + strings.TrimPrefix(t.SHA256, "cd:")
		}
		if strings.HasPrefix(t.SHA256, "radio:") {
			return "radio://" + strings.TrimPrefix(t.SHA256, "radio:")
		}
		return libSvc.TrackFilePath(t.SHA256, t.Ext)
	})
	pm.SetAnalysisLookup(func(sha string) (db.TrackAnalysis, bool) {
		a, err := store.GetTrackAnalysis(context.Background(), sha)
		if err != nil {
			return db.TrackAnalysis{}, false
		}
		return a, true
	})
	pm.SetOnTrackStarted(func(t db.Track, username string) {
		if strings.HasPrefix(t.SHA256, "cd:") || strings.HasPrefix(t.SHA256, "radio:") {
			return
		}
		if err := store.MarkTrackPlayed(context.Background(), t.SHA256); err != nil {
			log.Printf("warning: mark track played %s: %v", t.SHA256, err)
		}
		if username != "" {
			if err := store.RecordUserTrackPlay(context.Background(), username, t.SHA256); err != nil {
				log.Printf("warning: record user track play %s (%s): %v", t.SHA256, username, err)
			}
		}
		analyzerSvc.EnqueueTrack(t)
	})
	defer pm.Close()

	hub := ws.NewHub(pm)
	defer hub.Close()

	radioSvc := radio.NewService(store, pm, cfg, nil)
	player.SetRadioStreamOpener(radioSvc.OpenStream)
	radioSvc.SetOnStreamTitle(pm.UpdateTrackArtist)

	cdSvc := cd.NewService(store, libSvc, pm, cfg, nil, nil)
	defer cdSvc.Close()
	player.SetCDStreamOpener(cdSvc.OpenTrackStream)
	cdSvc.SetOnTrackImported(func(sha256 string) {
		hub.BroadcastLibraryUpdated(sha256)
		analyzerSvc.EnqueueSHA(sha256)
	})
	hub.SetCDStateProvider(
		func() any { return cdSvc.State() },
		func() (<-chan any, func()) {
			src, unsub := cdSvc.Subscribe()
			out := make(chan any, 16)
			go func() {
				defer close(out)
				for st := range src {
					out <- st
				}
			}()
			return out, unsub
		},
	)

	disco, err := discovery.Start(cfg.DiscoveryPort, cfg.Addr, audioMode)
	if err != nil {
		log.Printf("warning: LAN discovery unavailable: %v", err)
	} else if disco != nil {
		defer disco.Close()
		log.Printf("DropDeck LAN discovery listening on udp :%d", disco.Port())
	}

	syncSvc := ddsync.NewService(store, libSvc, plSvc, pm)
	defer syncSvc.Close()
	syncSvc.SetOnLibraryUpdated(hub.BroadcastLibraryUpdated)
	hub.SetSyncStateProvider(
		func() any { return syncSvc.State(context.Background()) },
		func() (<-chan any, func()) {
			src, unsub := syncSvc.Subscribe()
			out := make(chan any, 16)
			go func() {
				defer close(out)
				for st := range src {
					out <- st
				}
			}()
			return out, unsub
		},
	)
	hub.SetMultiRoomStateProvider(
		func() any { return syncSvc.MultiRoomState(context.Background()) },
		func() (<-chan any, func()) {
			src, unsub := syncSvc.SubscribeMultiRoom()
			out := make(chan any, 16)
			go func() {
				defer close(out)
				for st := range src {
					out <- st
				}
			}()
			return out, unsub
		},
	)

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, audioMode)
	srv.SetCDService(cdSvc)
	srv.SetLyricsService(lyricsSvc)
	srv.SetRadioService(radioSvc)
	srv.SetSyncService(syncSvc)
	httpSrv := &http.Server{
		Addr:              cfg.Addr,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}

	go func() {
		log.Printf("DropDeck backend listening on %s (data=%s, audio=%s)", cfg.Addr, cfg.DataDir, audioMode)
		if err := httpSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("http server: %v", err)
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = httpSrv.Shutdown(ctx)
}
