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
	Addr            string
	DataDir         string
	SampleRate      int
	ALSADevice      string
	ALSAMixer       string
	DiscoveryPort   int
	NoopPlayer      bool
	WipeLibrary     bool
	WipeStale       bool
	CDDevice        string
	FFmpegPath      string
	CDImportFormat   string
	CDImportBitrate  int
	CDImportTag      string
	LyricsEnabled    bool
	LyricsAPIBaseURL string
	RadioAPIBaseURL  string
}

// Load parses flags and environment variables into a Config.
func Load() Config {
	cfg := Config{
		Addr:            envOrDefault("DROPDECK_ADDR", ":8877"),
		DataDir:         envOrDefault("DROPDECK_DATA_DIR", "./data"),
		SampleRate:      envIntOrDefault("DROPDECK_SAMPLE_RATE", 44100),
		ALSADevice:      envOrDefault("DROPDECK_ALSA_DEVICE", "default"),
		ALSAMixer:       envOrDefault("DROPDECK_ALSA_MIXER", ""),
		DiscoveryPort:   envIntOrDefault("DROPDECK_DISCOVERY_PORT", 8877),
		NoopPlayer:      envBoolOrDefault("DROPDECK_NOOP_PLAYER", false),
		CDDevice:        envOrDefault("DROPDECK_CD_DEVICE", "auto"),
		FFmpegPath:      envOrDefault("DROPDECK_FFMPEG_PATH", "ffmpeg"),
		CDImportFormat:   envOrDefault("DROPDECK_CD_IMPORT_FORMAT", "opus"),
		CDImportBitrate:  envIntOrDefault("DROPDECK_CD_IMPORT_BITRATE", 160),
		CDImportTag:      envOrDefault("DROPDECK_CD_IMPORT_TAG", "CD-Import"),
		LyricsEnabled:    envBoolOrDefault("DROPDECK_LYRICS_ENABLED", true),
		LyricsAPIBaseURL: envOrDefault("DROPDECK_LYRICS_API_URL", "https://lrclib.net"),
		RadioAPIBaseURL:  envOrDefault("DROPDECK_RADIO_API_URL", ""),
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
	flag.StringVar(&cfg.CDDevice, "cd-device", cfg.CDDevice, "Optical CD drive path or 'auto' (e.g., /dev/sr0, D:)")
	flag.StringVar(&cfg.FFmpegPath, "ffmpeg-path", cfg.FFmpegPath, "Path to ffmpeg binary (defaults to 'ffmpeg' on PATH)")
	flag.StringVar(&cfg.CDImportFormat, "cd-import-format", cfg.CDImportFormat, "Default CD import format (opus, ogg, mp3, m4a)")
	flag.IntVar(&cfg.CDImportBitrate, "cd-import-bitrate", cfg.CDImportBitrate, "Default CD import bitrate in kbps")
	flag.StringVar(&cfg.CDImportTag, "cd-import-tag", cfg.CDImportTag, "Default searchable metadata tag written to imported CD tracks")
	flag.BoolVar(&cfg.LyricsEnabled, "lyrics-enabled", cfg.LyricsEnabled, "Automatically fetch track lyrics from lrclib.net")
	flag.StringVar(&cfg.LyricsAPIBaseURL, "lyrics-api-url", cfg.LyricsAPIBaseURL, "Base URL for lyrics API (defaults to https://lrclib.net)")
	flag.StringVar(&cfg.RadioAPIBaseURL, "radio-api-url", cfg.RadioAPIBaseURL, "Base URL for Radio Browser API (defaults to automatic mirror discovery)")

	flag.Usage = func() {
		out := flag.CommandLine.Output()
		fmt.Fprintf(out, "DropDeck — self-hosted remote audio player and shared music library\n\n")
		fmt.Fprintf(out, "Usage:\n  %s [flags]\n\n", filepath.Base(os.Args[0]))
		fmt.Fprintf(out, "Flags:\n")
		flag.PrintDefaults()
		fmt.Fprintf(out, "\nEnvironment variables (used as defaults when flags are omitted):\n")
		fmt.Fprintf(out, "  DROPDECK_ADDR, DROPDECK_DATA_DIR, DROPDECK_SAMPLE_RATE,\n")
		fmt.Fprintf(out, "  DROPDECK_ALSA_DEVICE, DROPDECK_ALSA_MIXER, DROPDECK_DISCOVERY_PORT,\n")
		fmt.Fprintf(out, "  DROPDECK_NOOP_PLAYER, DROPDECK_CD_DEVICE, DROPDECK_FFMPEG_PATH,\n")
		fmt.Fprintf(out, "  DROPDECK_CD_IMPORT_FORMAT, DROPDECK_CD_IMPORT_BITRATE, DROPDECK_CD_IMPORT_TAG,\n")
		fmt.Fprintf(out, "  DROPDECK_LYRICS_ENABLED, DROPDECK_LYRICS_API_URL, DROPDECK_RADIO_API_URL\n\n")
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

// CDCacheDir returns the cached Audio CD cover art directory.
func (c Config) CDCacheDir() string {
	return filepath.Join(c.DataDir, "cd_cache")
}

// RadioCacheDir returns the cached Internet Radio favicon directory.
func (c Config) RadioCacheDir() string {
	return filepath.Join(c.DataDir, "radio_cache")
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
