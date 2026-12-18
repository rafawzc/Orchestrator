// Package web expõe a API HTTP e a interface do orquestrador (contrato em docs/API.md).
package web

import (
	"embed"
	"io/fs"
	"log"
	"net/http"
	"sync"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/chains"
	"orchestrator/internal/config"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
)

//go:embed static
var staticFiles embed.FS

// Deps reúne tudo de que o servidor precisa; é montado em cmd/orchestrator.
type Deps struct {
	Config   config.Config
	Catalog  *bots.Catalog
	Store    *store.Store
	Runner   *runner.Manager
	Chains   *chains.Service
	Hub      *Hub
	Version  string
	Logger   *log.Logger     // opcional
	Shutdown func()          // chamado por POST /api/shutdown (opcional)
	Done     <-chan struct{} // fechado quando o processo está encerrando; libera os SSE
	Token    string          // token da sessão; sem ele nenhuma rota /api/ autentica
	// ConfigWarning é mostrado em /api/system quando a configuração foi ignorada.
	ConfigWarning string
}

// Server guarda as dependências compartilhadas pelos handlers.
type Server struct {
	Deps
	port    int
	started time.Time

	cfgMu    sync.Mutex // protege Config (alterada por PUT /api/system/settings)
	sessions sessions
}

// New monta o handler HTTP completo (rotas, interface e middleware de segurança).
func New(d Deps) http.Handler {
	s := &Server{Deps: d, port: d.Config.Port, started: time.Now()}
	mux := http.NewServeMux()
	s.routes(mux)
	return s.recoverPanic(s.protect(mux))
}

func (s *Server) logf(format string, args ...any) {
	if s.Logger != nil {
		s.Logger.Printf(format, args...)
	}
}

func (s *Server) config() config.Config {
	s.cfgMu.Lock()
	defer s.cfgMu.Unlock()
	return s.Config
}

func (s *Server) routes(mux *http.ServeMux) {
	sub, err := fs.Sub(staticFiles, "static")
	if err != nil {
		panic(err) // pasta embutida sempre existe; falha aqui é erro de build
	}
	files := http.FileServerFS(sub)
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		http.ServeFileFS(w, r, sub, "index.html")
	})
	mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		files.ServeHTTP(w, r)
	})
	mux.HandleFunc("GET /login", s.login)
	mux.HandleFunc("GET /api/", func(w http.ResponseWriter, r *http.Request) {
		writeError(w, http.StatusNotFound, "Rota não encontrada.")
	})

	mux.HandleFunc("GET /api/overview", s.overview)
	mux.HandleFunc("GET /api/bots", s.listBots)
	mux.HandleFunc("POST /api/bots/refresh", s.refreshBots)
	mux.HandleFunc("POST /api/bots/{id}/start", s.startBot)
	mux.HandleFunc("POST /api/bots/{id}/stop", s.stopBot)
	mux.HandleFunc("POST /api/bots/{id}/restart", s.restartBot)
	mux.HandleFunc("PUT /api/bots/{id}/settings", s.botSettings)
	mux.HandleFunc("GET /api/executions", s.executions)
	mux.HandleFunc("GET /api/logs", s.logs)
	mux.HandleFunc("GET /api/events", s.events)
	mux.HandleFunc("GET /api/alerts", s.alerts)
	mux.HandleFunc("POST /api/alerts/ack-all", s.ackAll)
	mux.HandleFunc("POST /api/alerts/{id}/ack", s.ackAlert)
	mux.HandleFunc("GET /api/chains", s.listChains)
	mux.HandleFunc("POST /api/chains", s.createChain)
	mux.HandleFunc("PUT /api/chains/{id}", s.updateChain)
	mux.HandleFunc("DELETE /api/chains/{id}", s.deleteChain)
	mux.HandleFunc("POST /api/chains/{id}/run", s.runChain)
	mux.HandleFunc("GET /api/chain-runs", s.chainRuns)
	mux.HandleFunc("GET /api/handoff/{bot}", s.handoffList)
	mux.HandleFunc("POST /api/handoff/{bot}/upload", s.handoffUpload)
	mux.HandleFunc("POST /api/handoff/{bot}/move", s.handoffMove)
	mux.HandleFunc("GET /api/system", s.system)
	mux.HandleFunc("PUT /api/system/settings", s.systemSettings)
	mux.HandleFunc("POST /api/shutdown", s.shutdown)
}
