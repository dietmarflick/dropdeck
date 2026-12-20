package player

import (
	"context"
	"log"
	"math"
	"strings"
	"sync"
	"time"

	"github.com/dropdeck/backend/internal/db"
	"github.com/gopxl/beep/v2"
)

// AnalysisVersion is incremented when the analysis formula changes so older entries can be refreshed.
const AnalysisVersion = 2

const (
	targetActiveRMSDB = -12.5
	peakCeilingDB     = -0.3
	minGainDB         = -12.0
	maxGainDB         = 9.0
	minEQTrimDB       = 0.0
	maxEQTrimDB       = 3.5
)

func linearToDB(v float64) float64 {
	if v <= 1e-12 {
		return -120.0
	}
	return 20 * math.Log10(v)
}

func dbToLinear(dbVal float64) float64 {
	return math.Pow(10, dbVal/20)
}

func clamp(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// AnalyzeStreamer scans an entire audio stream in pure Go and returns
// non-destructive loudness, peak, and subtle tonal balance parameters.
func AnalyzeStreamer(src beep.Streamer, sampleRate beep.SampleRate) (db.TrackAnalysis, error) {
	rate := float64(sampleRate)
	if rate <= 0 {
		rate = 44100
	}

	// Parallel stereo band filters for accurate tonal balance estimation (no phase-cancelled residual):
	// - Low band:  < 250 Hz
	// - Mid band:  bandpass centered at 1000 Hz
	// - High band: > 4000 Hz
	lowLP := newLowPassBiquad(rate, 250, 0.707)
	midBP := newBandPassBiquad(rate, 1000, 0.707)
	highHP := newHighPassBiquad(rate, 4000, 0.707)

	const bufFrames = 4096
	buf := make([][2]float64, bufFrames)
	gateSq := normGateRMS * normGateRMS

	var (
		activePowerSum float64
		activeCount    int64
		peak           float64
		lowSum         float64
		midSum         float64
		highSum        float64
	)

	for {
		n, ok := src.Stream(buf)
		for i := 0; i < n; i++ {
			l, r := buf[i][0], buf[i][1]
			if al := math.Abs(l); al > peak {
				peak = al
			}
			if ar := math.Abs(r); ar > peak {
				peak = ar
			}
			power := 0.5 * (l*l + r*r)
			if power >= gateSq {
				activePowerSum += power
				activeCount++

				lowL, lowR := lowLP.process(l, r)
				midL, midR := midBP.process(l, r)
				hiL, hiR := highHP.process(l, r)

				lowSum += 0.5 * (lowL*lowL + lowR*lowR)
				midSum += 0.5 * (midL*midL + midR*midR)
				highSum += 0.5 * (hiL*hiL + hiR*hiR)
			}
		}
		if !ok {
			break
		}
	}

	if err := src.Err(); err != nil {
		return db.TrackAnalysis{}, err
	}

	peakDB := linearToDB(peak)
	rmsDB := -120.0
	gainDB := 0.0
	eqLowDB := 0.0
	eqHighDB := 0.0

	if activeCount > 0 {
		rms := math.Sqrt(activePowerSum / float64(activeCount))
		rmsDB = linearToDB(rms)

		gainDB = clamp(targetActiveRMSDB-rmsDB, minGainDB, maxGainDB)
		// Respect peak headroom so static boost doesn't needlessly push peaks into the limiter.
		if peakDB > -100 && peakDB+gainDB > peakCeilingDB {
			maxSafe := peakCeilingDB - peakDB
			if maxSafe < gainDB {
				gainDB = clamp(maxSafe, minGainDB, maxGainDB)
			}
		}

		// Estimate gentle tonal balance relative to mid energy.
		// Baselines add subtle warmth (+2.0 dB) and air (+1.8 dB), never cutting below neutral.
		if midSum > 1e-12 {
			lowRelDB := 10 * math.Log10(math.Max(lowSum, 1e-12)/midSum)
			highRelDB := 10 * math.Log10(math.Max(highSum, 1e-12)/midSum)
			eqLowDB = clamp(2.0+(-2.0-lowRelDB)*0.25, minEQTrimDB, maxEQTrimDB)
			eqHighDB = clamp(1.8+(-8.0-highRelDB)*0.25, minEQTrimDB, maxEQTrimDB)
		} else {
			eqLowDB = 2.0
			eqHighDB = 1.8
		}
	}

	return db.TrackAnalysis{
		RMSDB:    math.Round(rmsDB*100) / 100,
		PeakDB:   math.Round(peakDB*100) / 100,
		GainDB:   math.Round(gainDB*100) / 100,
		EQLowDB:  math.Round(eqLowDB*100) / 100,
		EQHighDB: math.Round(eqHighDB*100) / 100,
		Version:  AnalysisVersion,
	}, nil
}

// AnalyzeFile opens filePath via DropDeck's pure-Go decoders and analyzes the whole track.
func AnalyzeFile(filePath string) (db.TrackAnalysis, error) {
	streamer, format, f, err := openAudioStream(filePath)
	if err != nil {
		return db.TrackAnalysis{}, err
	}
	defer func() {
		_ = streamer.Close()
		if f != nil {
			_ = f.Close()
		}
	}()
	return AnalyzeStreamer(streamer, format.SampleRate)
}

func newBandPassBiquad(sampleRate, freq, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	a0 := 1 + alpha
	return biquad{
		b0: alpha / a0,
		b1: 0,
		b2: -alpha / a0,
		a1: (-2 * cosW) / a0,
		a2: (1 - alpha) / a0,
	}
}

func newLowPassBiquad(sampleRate, freq, q float64) biquad {
	if sampleRate <= 0 || freq <= 0 || freq >= sampleRate*0.49 {
		return biquad{b0: 1}
	}
	w0 := 2 * math.Pi * freq / sampleRate
	cosW := math.Cos(w0)
	alpha := math.Sin(w0) / (2 * q)
	a0 := 1 + alpha
	return biquad{
		b0: ((1 - cosW) / 2) / a0,
		b1: (1 - cosW) / a0,
		b2: ((1 - cosW) / 2) / a0,
		a1: (-2 * cosW) / a0,
		a2: (1 - alpha) / a0,
	}
}

// AnalyzerService runs whole-track audio analysis on a single low-priority background worker.
type AnalyzerService struct {
	store       *db.Store
	resolvePath func(sha256, ext string) string
	onAnalyzed  func(db.TrackAnalysis)

	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup

	mu      sync.Mutex
	queue   []string
	pending map[string]struct{}
	wakeCh  chan struct{}
}

// NewAnalyzerService creates and starts a background track analyzer worker.
func NewAnalyzerService(store *db.Store, resolvePath func(sha256, ext string) string) *AnalyzerService {
	ctx, cancel := context.WithCancel(context.Background())
	s := &AnalyzerService{
		store:       store,
		resolvePath: resolvePath,
		ctx:         ctx,
		cancel:      cancel,
		pending:     make(map[string]struct{}),
		wakeCh:      make(chan struct{}, 1),
	}
	s.wg.Add(1)
	go s.run()
	return s
}

// SetOnAnalyzed registers an optional callback invoked after a track's analysis is saved.
func (s *AnalyzerService) SetOnAnalyzed(fn func(db.TrackAnalysis)) {
	s.mu.Lock()
	s.onAnalyzed = fn
	s.mu.Unlock()
}

// EnqueueTrack schedules a track for background analysis (no-op for virtual CD/radio tracks).
func (s *AnalyzerService) EnqueueTrack(t db.Track) {
	s.EnqueueSHA(t.SHA256)
}

// EnqueueSHA schedules a track SHA-256 for background analysis.
func (s *AnalyzerService) EnqueueSHA(sha string) {
	sha = strings.ToLower(strings.TrimSpace(sha))
	if sha == "" || strings.HasPrefix(sha, "cd:") || strings.HasPrefix(sha, "radio:") {
		return
	}
	s.mu.Lock()
	if _, exists := s.pending[sha]; !exists {
		s.pending[sha] = struct{}{}
		s.queue = append(s.queue, sha)
	}
	s.mu.Unlock()
	select {
	case s.wakeCh <- struct{}{}:
	default:
	}
}

// StartBackfill asynchronously queues all existing tracks missing current analysis after delay.
func (s *AnalyzerService) StartBackfill(delay time.Duration) {
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		if delay > 0 {
			timer := time.NewTimer(delay)
			defer timer.Stop()
			select {
			case <-s.ctx.Done():
				return
			case <-timer.C:
			}
		}
		tracks, err := s.store.ListUnanalyzedTracks(s.ctx, AnalysisVersion)
		if err != nil {
			log.Printf("warning: list unanalyzed tracks: %v", err)
			return
		}
		for _, t := range tracks {
			s.EnqueueSHA(t.SHA256)
		}
	}()
}

func (s *AnalyzerService) popNext() (string, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.queue) == 0 {
		return "", false
	}
	sha := s.queue[0]
	s.queue = s.queue[1:]
	return sha, true
}

func (s *AnalyzerService) done(sha string) {
	s.mu.Lock()
	delete(s.pending, sha)
	s.mu.Unlock()
}

func (s *AnalyzerService) run() {
	defer s.wg.Done()
	for {
		sha, ok := s.popNext()
		if !ok {
			select {
			case <-s.ctx.Done():
				return
			case <-s.wakeCh:
				continue
			}
		}

		s.processSHA(sha)
		s.done(sha)

		// Yield briefly between tracks to keep CPU usage gentle on low-power devices.
		select {
		case <-s.ctx.Done():
			return
		case <-time.After(150 * time.Millisecond):
		}
	}
}

func (s *AnalyzerService) processSHA(sha string) {
	if s.ctx.Err() != nil {
		return
	}
	// Skip if already analyzed at the current version.
	if existing, err := s.store.GetTrackAnalysis(s.ctx, sha); err == nil && existing.Version >= AnalysisVersion {
		return
	}
	track, err := s.store.GetTrack(s.ctx, sha)
	if err != nil {
		return
	}
	path := s.resolvePath(track.SHA256, track.Ext)
	if path == "" {
		return
	}
	analysis, err := AnalyzeFile(path)
	if err != nil {
		log.Printf("warning: analyze track %s failed: %v", sha, err)
		return
	}
	analysis.TrackSHA256 = sha
	if err := s.store.UpsertTrackAnalysis(s.ctx, analysis); err != nil {
		log.Printf("warning: store analysis for %s failed: %v", sha, err)
		return
	}
	s.mu.Lock()
	cb := s.onAnalyzed
	s.mu.Unlock()
	if cb != nil {
		cb(analysis)
	}
}

// Close stops the background worker and waits for it to finish.
func (s *AnalyzerService) Close() {
	s.cancel()
	s.wg.Wait()
}
