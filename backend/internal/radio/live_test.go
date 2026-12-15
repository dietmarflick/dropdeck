package radio

import (
	"context"
	"net/http"
	"os"
	"sync"
	"testing"
	"time"
)

func TestLiveBigFMAndTomorrowlandStreams(t *testing.T) {
	if os.Getenv("DROPDECK_LIVE_RADIO_TEST") != "1" {
		t.Skip("set DROPDECK_LIVE_RADIO_TEST=1 to run live network radio stream tests")
	}

	const bigFMURL = "https://stream.bigfm.de/tomorrowland/mp3-128/radiobrowser"

	// 1. Compare default Go HTTP transport (v0.6.0) vs newRadioHTTPClient against bigFM.
	for _, tc := range []struct {
		name   string
		client *http.Client
	}{
		{name: "http.DefaultClient (v0.6.0)", client: &http.Client{Timeout: 8 * time.Second}},
		{name: "newRadioHTTPClient (fixed)", client: newRadioHTTPClient(nil)},
	} {
		ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, bigFMURL, nil)
		req.Header.Set("User-Agent", defaultUserAgent)
		req.Header.Set("Icy-MetaData", "1")
		t0 := time.Now()
		resp, err := tc.client.Do(req)
		elapsed := time.Since(t0)
		if err != nil {
			t.Logf("%s: error after %v: %v", tc.name, elapsed, err)
		} else {
			t.Logf("%s: HTTP %d ct=%q metaint=%q in %v (final=%s)",
				tc.name, resp.StatusCode, resp.Header.Get("Content-Type"), resp.Header.Get("Icy-Metaint"), elapsed, resp.Request.URL.String())
			resp.Body.Close()
		}
		cancel()
	}

	// 2. Test OpenLiveStream across real Tomorrowland streams (both ffmpeg and pure-Go MP3 paths).
	streams := []struct {
		name   string
		url    string
		ffmpeg string
	}{
		{name: "bigFM Tomorrowland (ffmpeg)", url: bigFMURL, ffmpeg: "ffmpeg"},
		{name: "bigFM Tomorrowland (pure-Go MP3)", url: bigFMURL, ffmpeg: "nonexistent-ffmpeg-binary"},
		{name: "Sunshine Live MP3 (ffmpeg)", url: "http://stream.sunshine-live.de/live/mp3-192/stream.sunshine-live.de/", ffmpeg: "ffmpeg"},
		{name: "Sunshine Live MP3 (pure-Go MP3)", url: "http://stream.sunshine-live.de/live/mp3-192/stream.sunshine-live.de/", ffmpeg: "nonexistent-ffmpeg-binary"},
		{name: "538 Tomorrowland MP3 (ffmpeg)", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/OWR_WORLD_RADIO_NL.mp3", ffmpeg: "ffmpeg"},
		{name: "538 Tomorrowland MP3 (pure-Go MP3)", url: "https://playerservices.streamtheworld.com/api/livestream-redirect/OWR_WORLD_RADIO_NL.mp3", ffmpeg: "nonexistent-ffmpeg-binary"},
		{name: "One World Radio AAC+ (ffmpeg)", url: "http://playerservices.streamtheworld.com/api/livestream-redirect/OWR_INTERNATIONAL_ADP.aac", ffmpeg: "ffmpeg"},
		{name: "Tomorrowland DPG AAC+ (ffmpeg)", url: "https://streams.radio.dpgmedia.cloud/redirect/one_world_radio_qnl/aac?gdpr=1&gdpr_consent=", ffmpeg: "ffmpeg"},
	}

	for _, sc := range streams {
		t.Run(sc.name, func(t *testing.T) {
			var (
				mu    sync.Mutex
				title string
			)
			t0 := time.Now()
			ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
			defer cancel()

			// Hold mu across OpenLiveStream to mirror player.Manager.ReplaceQueueAndPlayAt holding m.mu
			// while onTitle invokes player.Manager.UpdateTrackArtist (which acquires m.mu).
			mu.Lock()
			streamer, format, err := OpenLiveStream(ctx, sc.url, sc.ffmpeg, nil, func(sTitle string) {
				mu.Lock()
				if title == "" {
					title = sTitle
				}
				mu.Unlock()
			})
			mu.Unlock()
			openDur := time.Since(t0)
			if err != nil {
				t.Fatalf("OpenLiveStream failed after %v: %v", openDur, err)
			}

			samples := make([][2]float64, 2048)
			n, ok := streamer.Stream(samples)
			nonZero := false
			for i := 0; i < n; i++ {
				if samples[i][0] != 0 || samples[i][1] != 0 {
					nonZero = true
					break
				}
			}

			closeStart := time.Now()
			closeErr := streamer.Close()
			closeDur := time.Since(closeStart)

			mu.Lock()
			gotTitle := title
			mu.Unlock()

			t.Logf("opened in %v | format=%+v | streamed=%d ok=%v nonZero=%v | icyTitle=%q | close=%v (err=%v)",
				openDur, format, n, ok, nonZero, gotTitle, closeDur, closeErr)

			if !ok || n == 0 {
				t.Fatalf("expected live PCM samples, got n=%d ok=%v err=%v", n, ok, streamer.Err())
			}
			if closeErr != nil {
				t.Fatalf("Close error: %v", closeErr)
			}
		})
	}
}
