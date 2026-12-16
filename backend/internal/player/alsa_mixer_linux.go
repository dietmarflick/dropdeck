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
	mapped  bool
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
		mappedArgs := append(baseAmixerArgs(card, true), "sget", ctrl)
		if out, err := exec.Command("amixer", mappedArgs...).Output(); err == nil && amixerPctRe.Match(out) {
			return &alsaMixer{card: card, control: ctrl, mapped: true}
		}
		rawArgs := append(baseAmixerArgs(card, false), "sget", ctrl)
		if out, err := exec.Command("amixer", rawArgs...).Output(); err == nil && amixerPctRe.Match(out) {
			return &alsaMixer{card: card, control: ctrl, mapped: false}
		}
	}
	return nil
}

func baseAmixerArgs(card string, mapped bool) []string {
	var args []string
	if mapped {
		args = append(args, "-M")
	}
	if card != "" {
		args = append(args, "-c", card)
	}
	return args
}

func (m *alsaMixer) GetVolume() (float64, bool) {
	if m == nil {
		return 0, false
	}
	args := append(baseAmixerArgs(m.card, m.mapped), "sget", m.control)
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
	args := append(baseAmixerArgs(m.card, m.mapped), "sset", m.control, fmt.Sprintf("%d%%", pct))
	if vol <= 0.001 {
		args = append(args, "mute")
	} else {
		args = append(args, "unmute")
	}
	return exec.Command("amixer", args...).Run() == nil
}
