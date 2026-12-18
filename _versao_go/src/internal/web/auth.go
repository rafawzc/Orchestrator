package web

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"net/http"
	"strings"
	"sync"
)

const (
	sessionCookie  = "orch_session"
	sessionIDBytes = 32
	maxSessions    = 64 // sessões simultâneas guardadas; as mais antigas saem primeiro
)

// sessions guarda, só em memória, os ids de sessão emitidos pelo /login. O cookie
// nunca carrega o token: se vazar, vale só até o orquestrador fechar.
type sessions struct {
	mu    sync.Mutex
	ids   map[string]struct{}
	order []string
}

func (s *sessions) create() (string, error) {
	b := make([]byte, sessionIDBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	id := hex.EncodeToString(b)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ids == nil {
		s.ids = map[string]struct{}{}
	}
	s.ids[id] = struct{}{}
	s.order = append(s.order, id)
	for len(s.order) > maxSessions {
		delete(s.ids, s.order[0])
		s.order = s.order[1:]
	}
	return id, nil
}

func (s *sessions) valid(id string) bool {
	if id == "" {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	_, ok := s.ids[id]
	return ok
}

// tokenMatches compara em tempo constante; token vazio nunca confere.
func (s *Server) tokenMatches(candidate string) bool {
	if s.Token == "" || candidate == "" {
		return false
	}
	a, b := sha256.Sum256([]byte(candidate)), sha256.Sum256([]byte(s.Token))
	return subtle.ConstantTimeCompare(a[:], b[:]) == 1
}

// authenticated aceita o cookie de sessão ou "Authorization: Bearer <token>"
// (este último para o encerrar.bat e scripts).
func (s *Server) authenticated(r *http.Request) bool {
	if s.Token != "" {
		if c, err := r.Cookie(sessionCookie); err == nil && s.sessions.valid(c.Value) {
			return true
		}
	}
	scheme, tok, ok := strings.Cut(r.Header.Get("Authorization"), " ")
	return ok && strings.EqualFold(scheme, "Bearer") && s.tokenMatches(strings.TrimSpace(tok))
}

// login troca o token (entregue só a quem abriu a janela) por um id de sessão aleatório.
func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if !s.tokenMatches(r.URL.Query().Get("t")) {
		writeError(w, http.StatusUnauthorized, "Token de sessão inválido.")
		return
	}
	id, err := s.sessions.create()
	if err != nil {
		s.logf("gerando sessão: %v", err)
		writeError(w, http.StatusInternalServerError, "Não foi possível criar a sessão.")
		return
	}
	http.SetCookie(w, &http.Cookie{
		Name: sessionCookie, Value: id, Path: "/",
		HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
	http.Redirect(w, r, "/", http.StatusSeeOther)
}
