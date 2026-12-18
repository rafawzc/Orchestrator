package web

import (
	"net/http"
	"runtime/debug"
	"strconv"
	"strings"
)

const contentSecurityPolicy = "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"

// protect aplica cabeçalhos de segurança e as defesas contra DNS rebinding e CSRF.
func (s *Server) protect(next http.Handler) http.Handler {
	port := strconv.Itoa(s.port)
	hosts := []string{"127.0.0.1:" + port, "localhost:" + port}
	origins := []string{"http://127.0.0.1:" + port, "http://localhost:" + port}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", contentSecurityPolicy)
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("X-Frame-Options", "DENY")
		if strings.HasPrefix(r.URL.Path, "/api/") {
			h.Set("Cache-Control", "no-store")
		}
		if !matchAny(r.Host, hosts) {
			writeError(w, http.StatusMisdirectedRequest, "Host não permitido.")
			return
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead && r.Method != http.MethodOptions {
			if r.Header.Get("X-Orch") != "1" {
				writeError(w, http.StatusForbidden, "Requisição recusada: cabeçalho X-Orch ausente.")
				return
			}
			if origin := r.Header.Get("Origin"); origin != "" && !matchAny(origin, origins) {
				writeError(w, http.StatusForbidden, "Requisição recusada: origem não permitida.")
				return
			}
		}
		if strings.HasPrefix(r.URL.Path, "/api/") && !s.authenticated(r) {
			writeError(w, http.StatusUnauthorized, "Sessão inválida: abra o orquestrador pelo atalho ou envie Authorization: Bearer.")
			return
		}
		next.ServeHTTP(w, r)
	})
}

func matchAny(v string, allowed []string) bool {
	for _, a := range allowed {
		if strings.EqualFold(v, a) {
			return true
		}
	}
	return false
}

// recoverPanic evita que um erro em um handler derrube o orquestrador.
func (s *Server) recoverPanic(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				s.logf("panic em %s %s: %v\n%s", r.Method, r.URL.Path, rec, debug.Stack())
				writeError(w, http.StatusInternalServerError, "Erro interno.")
			}
		}()
		next.ServeHTTP(w, r)
	})
}
