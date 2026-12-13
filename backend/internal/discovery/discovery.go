package discovery

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
)

const DiscoverProbe = "DROPDECK_DISCOVER_V1"

// Announcement is returned to LAN clients probing for DropDeck servers.
type Announcement struct {
	Service   string `json:"service"`
	Name      string `json:"name"`
	Port      int    `json:"port"`
	AudioMode string `json:"audio_mode"`
}

// Responder answers UDP broadcast discovery probes on the local network.
type Responder struct {
	conn *net.UDPConn
}

// Start binds a UDP socket on discoveryPort and responds to DROPDECK_DISCOVER_V1 probes.
func Start(discoveryPort int, httpAddr string, audioMode string) (*Responder, error) {
	if discoveryPort <= 0 {
		return nil, nil
	}

	httpPort := parsePort(httpAddr, 8877)
	hostname, err := os.Hostname()
	if err != nil || strings.TrimSpace(hostname) == "" {
		hostname = "DropDeck"
	}

	payload, err := json.Marshal(Announcement{
		Service:   "dropdeck",
		Name:      hostname,
		Port:      httpPort,
		AudioMode: audioMode,
	})
	if err != nil {
		return nil, err
	}

	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero, Port: discoveryPort})
	if err != nil {
		return nil, fmt.Errorf("listen udp :%d: %w", discoveryPort, err)
	}

	r := &Responder{conn: conn}
	go r.serve(payload)
	return r, nil
}

func (r *Responder) serve(payload []byte) {
	buf := make([]byte, 256)
	for {
		n, addr, err := r.conn.ReadFromUDP(buf)
		if err != nil {
			return
		}
		if strings.TrimSpace(string(buf[:n])) == DiscoverProbe {
			_, _ = r.conn.WriteToUDP(payload, addr)
		}
	}
}

// Port returns the bound UDP port (useful in tests when port 0 is passed).
func (r *Responder) Port() int {
	if r == nil || r.conn == nil {
		return 0
	}
	if addr, ok := r.conn.LocalAddr().(*net.UDPAddr); ok {
		return addr.Port
	}
	return 0
}

func (r *Responder) Close() error {
	if r == nil || r.conn == nil {
		return nil
	}
	return r.conn.Close()
}

func parsePort(addr string, fallback int) int {
	_, portStr, err := net.SplitHostPort(addr)
	if err == nil {
		if p, err := strconv.Atoi(portStr); err == nil && p > 0 {
			return p
		}
	}
	if strings.HasPrefix(addr, ":") {
		if p, err := strconv.Atoi(strings.TrimPrefix(addr, ":")); err == nil && p > 0 {
			return p
		}
	}
	return fallback
}
