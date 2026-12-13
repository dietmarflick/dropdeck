//go:build linux

package player

import (
	"fmt"
	"math"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
)

var (
	amixerPctRe  = regexp.MustCompile(`\[(\d+)%\]`)
	alsaCardRe   = regexp.MustCompile(`(?:plug)?hw:(\d+)`)
	defaultMixer = []string{"Master", "PCM", "Digital", "Headphone", "Speaker"}
)

type alsaMixer struct {
	card    string
	control string
}

func newALSAMixer(alsaDevice, preferredControl string) *alsaMixer {
	if _, err := exec.LookPath("amixer"); err != nil {
		return nil
	}

	card := ""
	if m := alsaCardRe.FindStringSubmatch(alsaDevice); len(m) == 2 {
		card = m[1]
	}

	candidates := defaultMixer
	if trimmed := strings.TrimSpace(preferredControl); trimmed != "" {
		candidates = []string{trimmed}
	}

	for _, ctrl := range candidates {
		args := baseAmixerArgs(card)
		args = append(args, "sget", ctrl)
		out, err := exec.Command("amixer", args...).Output()
		if err == nil && amixerPctRe.Match(out) {
			return &alsaMixer{card: card, control: ctrl}
		}
	}
	return nil
}

func baseAmixerArgs(card string) []string {
	if card != "" {
		return []string{"-c", card}
	}
	return nil
}

func (m *alsaMixer) GetVolume() (float64, bool) {
	if m == nil {
		return 0, false
	}
	args := append(baseAmixerArgs(m.card), "sget", m.control)
	out, err := exec.Command("amixer", args...).Output()
	if err != nil {
		return 0, false
	}
	match := amixerPctRe.FindSubmatch(out)
	if len(match) < 2 {
		return 0, false
	}
	pct, err := strconv.Atoi(string(match[1]))
	if err != nil {
		return 0, false
	}
	if strings.Contains(string(out), "[off]") {
		return 0, true
	}
	v := float64(pct) / 100.0
	if v < 0 {
		v = 0
	} else if v > 1 {
		v = 1
	}
	return v, true
}

func (m *alsaMixer) SetVolume(vol float64) bool {
	if m == nil {
		return false
	}
	if vol < 0 {
		vol = 0
	} else if vol > 1 {
		vol = 1
	}
	pct := int(math.Round(vol * 100))
	args := append(baseAmixerArgs(m.card), "sset", m.control, fmt.Sprintf("%d%%", pct))
	if vol <= 0.001 {
		args = append(args, "mute")
	} else {
		args = append(args, "unmute")
	}
	return exec.Command("amixer", args...).Run() == nil
}
