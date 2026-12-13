package discovery_test

import (
	"encoding/json"
	"net"
	"testing"
	"time"

	"github.com/dropdeck/backend/internal/discovery"
)

func TestResponderAnswersProbe(t *testing.T) {
	// Bind ephemeral UDP port via net.ListenUDP first, or pass a free port.
	probeConn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0})
	if err != nil {
		t.Fatalf("listen udp: %v", err)
	}
	freePort := probeConn.LocalAddr().(*net.UDPAddr).Port
	probeConn.Close()

	resp, err := discovery.Start(freePort, ":8877", "hardware")
	if err != nil {
		t.Fatalf("start responder: %v", err)
	}
	defer resp.Close()

	client, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: freePort})
	if err != nil {
		t.Fatalf("dial udp: %v", err)
	}
	defer client.Close()

	_ = client.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := client.Write([]byte(discovery.DiscoverProbe)); err != nil {
		t.Fatalf("write probe: %v", err)
	}

	buf := make([]byte, 512)
	n, err := client.Read(buf)
	if err != nil {
		t.Fatalf("read response: %v", err)
	}

	var ann discovery.Announcement
	if err := json.Unmarshal(buf[:n], &ann); err != nil {
		t.Fatalf("unmarshal announcement: %v", err)
	}
	if ann.Service != "dropdeck" || ann.Port != 8877 || ann.AudioMode != "hardware" {
		t.Fatalf("unexpected announcement: %+v", ann)
	}
}
