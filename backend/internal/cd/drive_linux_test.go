//go:build linux

package cd

import (
	"testing"
	"unsafe"
)

func TestLinuxTOCEntryBitfieldAndStructSizes(t *testing.T) {
	// Little-endian <uapi/linux/cdrom.h>: adr is bits 0..3, ctrl is bits 4..7.
	if !linuxTOCEntryIsAudio(0x01) { // adr=1, ctrl=0 (2-channel audio)
		t.Fatal("expected adr=1, ctrl=0 to be audio")
	}
	if !linuxTOCEntryIsAudio(0x21) { // adr=1, ctrl=2 (audio with digital copy permitted)
		t.Fatal("expected adr=1, ctrl=2 to be audio")
	}
	if linuxTOCEntryIsAudio(0x41) { // adr=1, ctrl=4 (data track)
		t.Fatal("expected adr=1, ctrl=4 to be non-audio data track")
	}

	if got := unsafe.Sizeof(linuxTOCEntry{}); got != 12 {
		t.Fatalf("sizeof(linuxTOCEntry) = %d, want 12", got)
	}
	if unsafe.Sizeof(uintptr(0)) == 8 {
		if got := unsafe.Sizeof(linuxReadAudio{}); got != 24 {
			t.Fatalf("sizeof(linuxReadAudio) = %d, want 24 on 64-bit", got)
		}
	}
}
