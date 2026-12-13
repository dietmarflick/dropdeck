package config

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
)

// Config holds runtime configuration for the DropDeck server.
type Config struct {
	Addr          string
	DataDir       string
	SampleRate    int
	ALSADevice    string
	ALSAMixer     string
	DiscoveryPort int
	NoopPlayer    bool
	WipeLibrary   bool
	WipeStale     bool
}

// Load parses flags and environment variables into a Config.
func Load() Config {
	cfg := Config{
		Addr:          envOrDefault("DROPDECK_ADDR", ":8877"),
		DataDir:       envOrDefault("DROPDECK_DATA_DIR", "./data"),
		SampleRate:    envIntOrDefault("DROPDECK_SAMPLE_RATE", 44100),
		ALSADevice:    envOrDefault("DROPDECK_ALSA_DEVICE", "default"),
		ALSAMixer:     envOrDefault("DROPDECK_ALSA_MIXER", ""),
		DiscoveryPort: envIntOrDefault("DROPDECK_DISCOVERY_PORT", 8877),
		NoopPlayer:    envBoolOrDefault("DROPDECK_NOOP_PLAYER", false),
	}

	flag.StringVar(&cfg.Addr, "addr", cfg.Addr, "HTTP listen address")
	flag.StringVar(&cfg.DataDir, "data-dir", cfg.DataDir, "Directory for database, tracks, and user playlists")
	flag.IntVar(&cfg.SampleRate, "sample-rate", cfg.SampleRate, "Audio output sample rate (Hz)")
	flag.StringVar(&cfg.ALSADevice, "alsa-device", cfg.ALSADevice, "ALSA playback device name on Linux (e.g., default, plughw:0,0)")
	flag.StringVar(&cfg.ALSAMixer, "alsa-mixer", cfg.ALSAMixer, "ALSA hardware mixer control name (auto-detected if empty)")
	flag.IntVar(&cfg.DiscoveryPort, "discovery-port", cfg.DiscoveryPort, "UDP port for LAN auto-discovery (0 to disable)")
	flag.BoolVar(&cfg.NoopPlayer, "noop-player", cfg.NoopPlayer, "Use headless NoopPlayer instead of audio hardware")
	flag.BoolVar(&cfg.WipeLibrary, "wipe-library", false, "Wipe all tracks, audio files, and cover cache from the library and exit")
	flag.BoolVar(&cfg.WipeStale, "wipe-stale", false, "Wipe tracks that were never played or not played for more than 30 days and exit")

	flag.Usage = func() {
		out := flag.CommandLine.Output()
		fmt.Fprintf(out, "DropDeck — self-hosted remote audio player and shared music library\n\n")
		fmt.Fprintf(out, "Usage:\n  %s [flags]\n\n", filepath.Base(os.Args[0]))
		fmt.Fprintf(out, "Flags:\n")
		flag.PrintDefaults()
		fmt.Fprintf(out, "\nEnvironment variables (used as defaults when flags are omitted):\n")
		fmt.Fprintf(out, "  DROPDECK_ADDR, DROPDECK_DATA_DIR, DROPDECK_SAMPLE_RATE,\n")
		fmt.Fprintf(out, "  DROPDECK_ALSA_DEVICE, DROPDECK_ALSA_MIXER, DROPDECK_DISCOVERY_PORT,\n")
		fmt.Fprintf(out, "  DROPDECK_NOOP_PLAYER\n\n")
		fmt.Fprintf(out, "Examples:\n")
		fmt.Fprintf(out, "  %s --addr :8877 --data-dir ./data\n", filepath.Base(os.Args[0]))
		fmt.Fprintf(out, "  %s --data-dir ./data --wipe-stale\n", filepath.Base(os.Args[0]))
		fmt.Fprintf(out, "  %s --data-dir ./data --wipe-library\n", filepath.Base(os.Args[0]))
	}
	flag.Parse()

	return cfg
}

// TracksDir returns the global deduplicated audio storage directory.
func (c Config) TracksDir() string {
	return filepath.Join(c.DataDir, "tracks")
}

// CoversDir returns the cached track cover art directory.
func (c Config) CoversDir() string {
	return filepath.Join(c.DataDir, "covers")
}

// UsersDir returns the root directory for per-user data and playlists.
func (c Config) UsersDir() string {
	return filepath.Join(c.DataDir, "users")
}

// DBPath returns the SQLite database file path.
func (c Config) DBPath() string {
	return filepath.Join(c.DataDir, "dropdeck.db")
}

func envOrDefault(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func envIntOrDefault(key string, fallback int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return fallback
}

func envBoolOrDefault(key string, fallback bool) bool {
	if v := os.Getenv(key); v != "" {
		if b, err := strconv.ParseBool(v); err == nil {
			return b
		}
	}
	return fallback
}
