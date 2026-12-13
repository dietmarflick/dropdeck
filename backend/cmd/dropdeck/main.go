package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/dropdeck/backend/internal/auth"
	"github.com/dropdeck/backend/internal/config"
	"github.com/dropdeck/backend/internal/db"
	"github.com/dropdeck/backend/internal/discovery"
	"github.com/dropdeck/backend/internal/library"
	"github.com/dropdeck/backend/internal/player"
	"github.com/dropdeck/backend/internal/playlist"
	"github.com/dropdeck/backend/internal/server"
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
	plSvc := playlist.NewService(store, cfg.UsersDir())
	if err := plSvc.SyncAllFromDisk(context.Background()); err != nil {
		log.Printf("warning: failed to sync playlists from disk: %v", err)
	}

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
		return libSvc.TrackFilePath(t.SHA256, t.Ext)
	})
	defer pm.Close()

	hub := ws.NewHub(pm)
	defer hub.Close()

	disco, err := discovery.Start(cfg.DiscoveryPort, cfg.Addr, audioMode)
	if err != nil {
		log.Printf("warning: LAN discovery unavailable: %v", err)
	} else if disco != nil {
		defer disco.Close()
		log.Printf("DropDeck LAN discovery listening on udp :%d", disco.Port())
	}

	srv := server.New(store, authSvc, libSvc, plSvc, pm, hub, audioMode)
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
