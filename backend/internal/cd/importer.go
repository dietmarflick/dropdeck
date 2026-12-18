package cd

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

func (s *Service) runImportJob(ctx context.Context, done chan struct{}, req ImportRequest, username string, settings ImportSettings, snapshot CDState, selectedTracks []CDTrack, coverPath, coverMime string, coverBytes []byte) {
	defer func() {
		s.mu.Lock()
		s.importCancel = nil
		if s.importDone == done {
			s.importDone = nil
		}
		s.mu.Unlock()
		close(done)
	}()

	albumArtist := strings.TrimSpace(req.Artist)
	if albumArtist == "" {
		albumArtist = strings.TrimSpace(snapshot.Artist)
	}
	if albumArtist == "" {
		albumArtist = "Unknown Artist"
	}

	album := strings.TrimSpace(req.Album)
	if album == "" {
		album = strings.TrimSpace(snapshot.Album)
	}
	if album == "" {
		album = "Unknown Album"
	}

	year := strings.TrimSpace(req.Year)
	if year == "" {
		year = strings.TrimSpace(snapshot.Year)
	}

	tagValue := settings.Tag
	if req.Tag != nil {
		tagValue = strings.TrimSpace(*req.Tag)
	}

	totalDiscTracks := len(snapshot.Tracks)
	if totalDiscTracks < len(selectedTracks) {
		totalDiscTracks = len(selectedTracks)
	}

	ext := "." + settings.Format
	importedSHAs := make([]string, 0, len(selectedTracks))

	for idx, tr := range selectedTracks {
		if ctx.Err() != nil {
			s.finishImportJob(ctx.Err().Error(), importedSHAs)
			return
		}

		title := strings.TrimSpace(req.TrackTitles[tr.Number])
		if title == "" {
			title = strings.TrimSpace(tr.Title)
		}
		if title == "" {
			title = fmt.Sprintf("Track %d", tr.Number)
		}

		trackArtist := strings.TrimSpace(tr.Artist)
		if trackArtist == "" || (strings.TrimSpace(req.Artist) != "" && strings.TrimSpace(req.Artist) != strings.TrimSpace(snapshot.Artist)) {
			trackArtist = albumArtist
		}

		s.updateImportProgress(ImportJobState{
			Active:          true,
			DiscID:          snapshot.DiscID,
			TotalTracks:     len(selectedTracks),
			CompletedTracks: idx,
			CurrentTrack:    tr.Number,
			CurrentTitle:    title,
			Phase:           "reading",
			TrackProgress:   0,
			OverallProgress: float64(idx) / float64(len(selectedTracks)),
			ImportedSHA256s: append([]string(nil), importedSHAs...),
		})

		tmpFile, err := os.CreateTemp("", fmt.Sprintf("dropdeck-cd-%02d-*%s", tr.Number, ext))
		if err != nil {
			s.finishImportJob(fmt.Sprintf("create temp file: %v", err), importedSHAs)
			return
		}
		tmpPath := tmpFile.Name()
		_ = tmpFile.Close()

		err = s.ripAndEncodeTrack(
			ctx,
			tr,
			tmpPath,
			settings,
			title,
			trackArtist,
			album,
			albumArtist,
			year,
			tagValue,
			totalDiscTracks,
			coverPath,
			coverMime,
			coverBytes,
			func(trackFrac float64) {
				overall := (float64(idx) + trackFrac) / float64(len(selectedTracks))
				s.updateImportProgress(ImportJobState{
					Active:          true,
					DiscID:          snapshot.DiscID,
					TotalTracks:     len(selectedTracks),
					CompletedTracks: idx,
					CurrentTrack:    tr.Number,
					CurrentTitle:    title,
					Phase:           "reading",
					TrackProgress:   trackFrac,
					OverallProgress: overall,
					ImportedSHA256s: append([]string(nil), importedSHAs...),
				})
			},
		)
		if err != nil {
			_ = os.Remove(tmpPath)
			s.finishImportJob(err.Error(), importedSHAs)
			return
		}

		s.updateImportProgress(ImportJobState{
			Active:          true,
			DiscID:          snapshot.DiscID,
			TotalTracks:     len(selectedTracks),
			CompletedTracks: idx,
			CurrentTrack:    tr.Number,
			CurrentTitle:    title,
			Phase:           "saving",
			TrackProgress:   1,
			OverallProgress: (float64(idx) + 0.95) / float64(len(selectedTracks)),
			ImportedSHA256s: append([]string(nil), importedSHAs...),
		})

		origFilename := fmt.Sprintf("%02d - %s%s", tr.Number, sanitizeFilenamePart(title), ext)
		stored, _, err := s.library.ImportLocalFile(ctx, tmpPath, origFilename, username, coverBytes, coverMime)
		_ = os.Remove(tmpPath)
		if err != nil {
			s.finishImportJob(fmt.Sprintf("import track %d: %v", tr.Number, err), importedSHAs)
			return
		}

		importedSHAs = append(importedSHAs, stored.SHA256)
		s.markTrackImported(snapshot.DiscID, tr.Number, stored.SHA256)
		if s.onTrackImported != nil {
			s.onTrackImported(stored.SHA256)
		}
	}

	s.finishImportJob("", importedSHAs)
}

func (s *Service) ripAndEncodeTrack(
	ctx context.Context,
	tr CDTrack,
	outPath string,
	settings ImportSettings,
	title, trackArtist, album, albumArtist, year, tagValue string,
	totalTracks int,
	coverPath, coverMime string,
	coverBytes []byte,
	onProgress func(float64),
) error {
	args := []string{
		"-y", "-v", "error",
		"-f", "s16le",
		"-ar", strconv.Itoa(CDDASampleRate),
		"-ac", "2",
		"-i", "pipe:0",
	}

	embedWithFFmpeg := coverPath != "" && (settings.Format == "mp3" || settings.Format == "m4a")
	if embedWithFFmpeg {
		args = append(args,
			"-i", coverPath,
			"-map", "0:a",
			"-map", "1:v",
			"-c:v", "copy",
			"-disposition:v:0", "attached_pic",
		)
	}

	bitrateArg := fmt.Sprintf("%dk", settings.BitrateKbps)
	switch settings.Format {
	case "opus":
		args = append(args, "-c:a", "libopus", "-b:a", bitrateArg, "-vbr", "on", "-compression_level", "10")
	case "ogg":
		args = append(args, "-c:a", "libvorbis", "-b:a", bitrateArg)
	case "mp3":
		args = append(args, "-c:a", "libmp3lame", "-b:a", bitrateArg, "-id3v2_version", "3")
	case "m4a":
		args = append(args, "-c:a", "aac", "-b:a", bitrateArg, "-movflags", "+faststart")
	default:
		return fmt.Errorf("unsupported format %q", settings.Format)
	}

	var metaPairs []struct{ k, v string }
	if settings.Format == "opus" || settings.Format == "ogg" {
		// VorbisComment / OpusTags store tracknumber and tracktotal as separate integer tags
		// and use albumartist (no underscore). Passing "track=N/total" would write TRACKNUMBER=N/total,
		// which breaks integer parsing in dhowden/tag.
		metaPairs = []struct{ k, v string }{
			{"title", title},
			{"artist", trackArtist},
			{"album", album},
			{"albumartist", albumArtist},
			{"tracknumber", strconv.Itoa(tr.Number)},
			{"tracktotal", strconv.Itoa(totalTracks)},
		}
	} else {
		metaPairs = []struct{ k, v string }{
			{"title", title},
			{"artist", trackArtist},
			{"album", album},
			{"album_artist", albumArtist},
			{"track", fmt.Sprintf("%d/%d", tr.Number, totalTracks)},
		}
	}
	if year != "" {
		metaPairs = append(metaPairs, struct{ k, v string }{"date", year})
	}
	if tagValue != "" {
		metaPairs = append(metaPairs, struct{ k, v string }{"comment", tagValue})
	}
	for _, kv := range metaPairs {
		args = append(args, "-metadata", kv.k+"="+kv.v)
		if settings.Format == "opus" || settings.Format == "ogg" {
			args = append(args, "-metadata:s:a:0", kv.k+"="+kv.v)
		}
	}
	args = append(args, outPath)

	cmd := exec.CommandContext(ctx, s.ffmpegPath, args...)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return fmt.Errorf("ffmpeg stdin pipe: %w", err)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr

	if err := cmd.Start(); err != nil {
		_ = stdin.Close()
		return fmt.Errorf("start ffmpeg: %w", err)
	}

	totalSectors := tr.EndLBA - tr.StartLBA
	if totalSectors <= 0 {
		_ = stdin.Close()
		_ = cmd.Wait()
		return fmt.Errorf("track %d has empty sector range", tr.Number)
	}

	const chunkSectors = 26
	buf := make([]byte, chunkSectors*SectorSize)
	doneSectors := 0
	lastNotify := time.Now()

	for doneSectors < totalSectors {
		if ctx.Err() != nil {
			_ = stdin.Close()
			_ = cmd.Wait()
			return ctx.Err()
		}
		toRead := totalSectors - doneSectors
		if toRead > chunkSectors {
			toRead = chunkSectors
		}

		s.driveMu.Lock()
		nRead, readErr := s.drive.ReadSectors(tr.StartLBA+doneSectors, toRead, buf)
		s.driveMu.Unlock()

		if nRead > 0 {
			if _, wErr := stdin.Write(buf[:nRead*SectorSize]); wErr != nil {
				_ = stdin.Close()
				_ = cmd.Wait()
				return fmt.Errorf("write pcm to ffmpeg: %w (%s)", wErr, strings.TrimSpace(stderr.String()))
			}
			doneSectors += nRead
		}
		if readErr != nil {
			_ = stdin.Close()
			_ = cmd.Wait()
			return fmt.Errorf("read CD track %d: %w", tr.Number, readErr)
		}
		if nRead == 0 {
			break
		}

		if time.Since(lastNotify) >= 250*time.Millisecond {
			lastNotify = time.Now()
			onProgress(float64(doneSectors) / float64(totalSectors))
		}
	}

	if err := stdin.Close(); err != nil {
		_ = cmd.Wait()
		return fmt.Errorf("close ffmpeg stdin: %w", err)
	}
	if err := cmd.Wait(); err != nil {
		return fmt.Errorf("ffmpeg encode failed: %v (%s)", err, strings.TrimSpace(stderr.String()))
	}

	if (settings.Format == "opus" || settings.Format == "ogg") && len(coverBytes) > 0 {
		if err := EmbedOggCover(outPath, coverBytes, coverMime); err != nil {
			return fmt.Errorf("embed cover art: %w", err)
		}
	}
	return nil
}

func sanitizeFilenamePart(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return "track"
	}
	replacer := strings.NewReplacer(
		"/", "-",
		"\\", "-",
		":", "-",
		"*", "_",
		"?", "",
		"\"", "'",
		"<", "(",
		">", ")",
		"|", "-",
	)
	out := strings.TrimSpace(replacer.Replace(s))
	if out == "" || out == "." || out == ".." {
		return "track"
	}
	return filepath.Base(out)
}

func filterAndOrderTracks(all []CDTrack, requested []int) ([]CDTrack, error) {
	if len(requested) == 0 {
		out := make([]CDTrack, len(all))
		copy(out, all)
		return out, nil
	}
	byNum := make(map[int]CDTrack, len(all))
	for _, t := range all {
		byNum[t.Number] = t
	}
	seen := make(map[int]bool, len(requested))
	out := make([]CDTrack, 0, len(requested))
	for _, n := range requested {
		if seen[n] {
			continue
		}
		tr, ok := byNum[n]
		if !ok {
			return nil, fmt.Errorf("track %d not found on disc", n)
		}
		seen[n] = true
		out = append(out, tr)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Number < out[j].Number })
	return out, nil
}
