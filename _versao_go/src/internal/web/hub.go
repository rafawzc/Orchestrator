package web

import (
	"encoding/json"
	"sync"
)

// Hub distribui eventos para as abas abertas via Server-Sent Events.
type Hub struct {
	mu   sync.Mutex
	subs map[chan []byte]struct{}
}

func NewHub() *Hub { return &Hub{subs: map[chan []byte]struct{}{}} }

// maxSubscribers limita as abas com SSE abertas ao mesmo tempo.
const maxSubscribers = 10

func (h *Hub) Publish(kind string, data any) {
	h.mu.Lock()
	idle := len(h.subs) == 0
	h.mu.Unlock()
	if idle {
		return // ninguém ouvindo: nem serializa
	}
	raw, err := json.Marshal(map[string]any{"type": kind, "data": data})
	if err != nil {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for ch := range h.subs {
		select {
		case ch <- raw:
		default: // aba lenta: descarta em vez de travar os bots
		}
	}
}

// subscribe registra um assinante; false quando o limite de abas foi atingido.
func (h *Hub) subscribe() (chan []byte, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.subs) >= maxSubscribers {
		return nil, false
	}
	ch := make(chan []byte, 256)
	h.subs[ch] = struct{}{}
	return ch, true
}

func (h *Hub) unsubscribe(ch chan []byte) {
	h.mu.Lock()
	delete(h.subs, ch)
	h.mu.Unlock()
}
