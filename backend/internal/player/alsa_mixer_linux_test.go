//go:build linux

package player

import (
	"reflect"
	"testing"
)

func TestBaseAmixerArgs(t *testing.T) {
	cases := []struct {
		card   string
		mapped bool
		want   []string
	}{
		{"", true, []string{"-M"}},
		{"1", true, []string{"-M", "-c", "1"}},
		{"1", false, []string{"-c", "1"}},
		{"", false, nil},
	}

	for _, tc := range cases {
		got := baseAmixerArgs(tc.card, tc.mapped)
		if !reflect.DeepEqual(got, tc.want) {
			t.Fatalf("baseAmixerArgs(%q, %v) = %v, want %v", tc.card, tc.mapped, got, tc.want)
		}
	}
}
