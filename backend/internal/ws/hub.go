package ws

import (
	"context"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/dropdeck/backend/internal/player"
)

type Envelope struct {
	Type string `json:"type"`
	Data any    `json:"data"`
}

// Hub manages WebSocket clients and broadcasts real-time playback and library events.
type Hub struct {
	player player.Player

	mu                sync.Mutex
	clients           map[*client]struct{}
	cdSnapshot        func() any
	syncSnapshot      func() any
	multiRoomSnapshot func() any

	stopOnce sync.Once
	stopCh   chan struct{}
}

type client struct {
	conn *websocket.Conn
	send chan Envelope
}

func NewHub(p player.Player) *Hub {
	h := &Hub{
		player:  p,
		clients: make(map[*client]struct{}),
		stopCh:  make(chan struct{}),
	}
	go h.run()
	return h
}

func (h *Hub) run() {
	sub, unsub := h.player.Subscribe()
	defer unsub()

	for {
		select {
		case <-h.stopCh:
			return
		case st, ok := <-sub:
			if !ok {
				return
			}
			h.broadcast(Envelope{Type: "player_state", Data: st})
		}
	}
}

func (h *Hub) Close() {
	h.stopOnce.Do(func() {
		close(h.stopCh)
	})
}

func (h *Hub) BroadcastLibraryUpdated(sha256 string) {
	h.broadcast(Envelope{
		Type: "library_updated",
		Data: map[string]string{"sha256": sha256},
	})
}

func (h *Hub) SetCDStateProvider(snapshot func() any, subscribe func() (<-chan any, func())) {
	h.mu.Lock()
	h.cdSnapshot = snapshot
	h.mu.Unlock()

	if subscribe == nil {
		return
	}
	go func() {
		sub, unsub := subscribe()
		defer unsub()
		for {
			select {
			case <-h.stopCh:
				return
			case st, ok := <-sub:
				if !ok {
					return
				}
				h.broadcast(Envelope{Type: "cd_state", Data: st})
			}
		}
	}()
}

func (h *Hub) SetSyncStateProvider(snapshot func() any, subscribe func() (<-chan any, func())) {
	h.mu.Lock()
	h.syncSnapshot = snapshot
	h.mu.Unlock()

	if subscribe == nil {
		return
	}
	go func() {
		sub, unsub := subscribe()
		defer unsub()
		for {
			select {
			case <-h.stopCh:
				return
			case st, ok := <-sub:
				if !ok {
					return
				}
				h.broadcast(Envelope{Type: "sync_state", Data: st})
			}
		}
	}()
}

func (h *Hub) SetMultiRoomStateProvider(snapshot func() any, subscribe func() (<-chan any, func())) {
	h.mu.Lock()
	h.multiRoomSnapshot = snapshot
	h.mu.Unlock()

	if subscribe == nil {
		return
	}
	go func() {
		sub, unsub := subscribe()
		defer unsub()
		for {
			select {
			case <-h.stopCh:
				return
			case st, ok := <-sub:
				if !ok {
					return
				}
				h.broadcast(Envelope{Type: "multiroom_state", Data: st})
			}
		}
	}()
}

func (h *Hub) BroadcastError(msg string) {
	h.broadcast(Envelope{
		Type: "error",
		Data: map[string]string{"message": msg},
	})
}

func (h *Hub) broadcast(env Envelope) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for c := range h.clients {
		select {
		case c.send <- env:
		default:
		}
	}
}

// ServeHTTP upgrades an HTTP request to a WebSocket connection.
func (h *Hub) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	conn, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		InsecureSkipVerify: true,
	})
	if err != nil {
		return
	}
	defer conn.CloseNow()

	c := &client{
		conn: conn,
		send: make(chan Envelope, 32),
	}

	// Queue initial snapshot before registering client so it can never block on a full channel.
	c.send <- Envelope{Type: "player_state", Data: h.player.State()}
	h.mu.Lock()
	cdSnap := h.cdSnapshot
	syncSnap := h.syncSnapshot
	mrSnap := h.multiRoomSnapshot
	h.mu.Unlock()
	if cdSnap != nil {
		c.send <- Envelope{Type: "cd_state", Data: cdSnap()}
	}
	if syncSnap != nil {
		c.send <- Envelope{Type: "sync_state", Data: syncSnap()}
	}
	if mrSnap != nil {
		c.send <- Envelope{Type: "multiroom_state", Data: mrSnap()}
	}

	h.mu.Lock()
	h.clients[c] = struct{}{}
	h.mu.Unlock()

	defer func() {
		h.mu.Lock()
		delete(h.clients, c)
		h.mu.Unlock()
		close(c.send)
	}()

	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()

	go func() {
		defer cancel()
		for {
			if _, _, err := conn.Read(ctx); err != nil {
				return
			}
		}
	}()

	pingTicker := time.NewTicker(25 * time.Second)
	defer pingTicker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-pingTicker.C:
			pingCtx, pingCancel := context.WithTimeout(ctx, 10*time.Second)
			err := conn.Ping(pingCtx)
			pingCancel()
			if err != nil {
				return
			}
		case env, ok := <-c.send:
			if !ok {
				return
			}
			writeCtx, writeCancel := context.WithTimeout(ctx, 5*time.Second)
			err := wsjson.Write(writeCtx, conn, env)
			writeCancel()
			if err != nil {
				return
			}
		}
	}
}
