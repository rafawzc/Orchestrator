package web

import (
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"orchestrator/internal/chains"
	"orchestrator/internal/store"
)

const (
	pingInterval    = 20 * time.Second
	sseWriteTimeout = 10 * time.Second // cliente que não lê por mais que isso é desconectado
)

// intParam lê um inteiro opcional da query; valor ausente devolve 0.
func intParam(r *http.Request, name string) (int, bool) {
	q := r.URL.Query().Get(name)
	if q == "" {
		return 0, true
	}
	n, err := strconv.Atoi(q)
	return n, err == nil && n >= 0
}

func (s *Server) executions(w http.ResponseWriter, r *http.Request) {
	limit, ok := intParam(r, "limit")
	if !ok {
		writeError(w, http.StatusBadRequest, "Parâmetro limit inválido.")
		return
	}
	writeJSON(w, http.StatusOK, s.Store.Executions(r.URL.Query().Get("bot"), limit))
}

func (s *Server) logs(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	limit, ok1 := intParam(r, "limit")
	exec, ok2 := intParam(r, "execution")
	since, ok3 := intParam(r, "since")
	if !ok1 || !ok2 || !ok3 {
		writeError(w, http.StatusBadRequest, "Parâmetro numérico inválido.")
		return
	}
	out := s.Store.Logs(store.LogQuery{
		BotID: q.Get("bot"), ExecID: int64(exec), Level: q.Get("level"),
		Text: q.Get("q"), SinceID: int64(since), Limit: limit,
	})
	if out == nil {
		out = []store.LogEntry{}
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) alerts(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.Store.Alerts())
}

func (s *Server) ackAll(w http.ResponseWriter, r *http.Request) {
	s.Store.AckAlert(0)
	writeOK(w)
}

func (s *Server) ackAlert(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		writeError(w, http.StatusBadRequest, "Id de alerta inválido.")
		return
	}
	s.Store.AckAlert(id)
	writeOK(w)
}

// events mantém a conexão SSE aberta enviando eventos e um ping a cada 20 s.
func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	ch, ok := s.Hub.subscribe()
	if !ok {
		writeError(w, http.StatusServiceUnavailable, "Abas abertas demais: feche alguma e tente de novo.")
		return
	}
	defer s.Hub.unsubscribe(ch)
	rc := http.NewResponseController(w)
	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-store")
	h.Set("Connection", "keep-alive")
	w.WriteHeader(http.StatusOK)
	_ = rc.SetWriteDeadline(time.Now().Add(sseWriteTimeout))
	if _, err := fmt.Fprint(w, "retry: 3000\n: ping\n\n"); err != nil || rc.Flush() != nil {
		return
	}
	ticker := time.NewTicker(pingInterval)
	defer ticker.Stop()
	for {
		var frame string
		select {
		case <-r.Context().Done():
			return
		case <-s.Done:
			return
		case msg := <-ch:
			frame = "data: " + string(msg) + "\n\n"
		case <-ticker.C:
			frame = ": ping\n\n"
		}
		_ = rc.SetWriteDeadline(time.Now().Add(sseWriteTimeout))
		if _, err := fmt.Fprint(w, frame); err != nil || rc.Flush() != nil {
			return
		}
	}
}

// ---------- cadeias ----------

// chainError traduz erros do serviço de cadeias para status HTTP com mensagem controlada.
func (s *Server) chainError(w http.ResponseWriter, err error, fallback string) {
	var invalid *chains.InvalidError
	switch {
	case errors.As(err, &invalid):
		writeError(w, http.StatusBadRequest, invalid.Msg)
	case errors.Is(err, chains.ErrNotFound):
		writeError(w, http.StatusNotFound, "Cadeia não encontrada.")
	case errors.Is(err, chains.ErrDuplicateName):
		writeError(w, http.StatusConflict, "Já existe uma cadeia com esse nome.")
	case errors.Is(err, chains.ErrAlreadyRunning):
		writeError(w, http.StatusConflict, "Esta cadeia já está rodando.")
	case errors.Is(err, chains.ErrClosed):
		writeError(w, http.StatusServiceUnavailable, "O orquestrador está encerrando.")
	default:
		s.logf("cadeias: %v", err)
		writeError(w, http.StatusInternalServerError, fallback)
	}
}

func (s *Server) listChains(w http.ResponseWriter, r *http.Request) {
	list := s.Chains.List()
	if list == nil {
		list = []chains.Chain{}
	}
	writeJSON(w, http.StatusOK, list)
}

// validChain confere nome, tamanho e se todos os passos são bots conhecidos.
func (s *Server) validChain(c chains.Chain) string {
	name := strings.TrimSpace(c.Name)
	switch {
	case name == "" || len(name) > chains.MaxNameLen:
		return "Nome da cadeia deve ter de 1 a 80 caracteres."
	case len(c.Steps) == 0 || len(c.Steps) > chains.MaxSteps:
		return "A cadeia precisa de 1 a 50 bots."
	}
	for _, id := range c.Steps {
		if _, ok := s.Catalog.Lookup(id); !ok {
			return "A cadeia usa um bot que não existe."
		}
	}
	return ""
}

func (s *Server) saveChain(w http.ResponseWriter, c chains.Chain) {
	if msg := s.validChain(c); msg != "" {
		writeError(w, http.StatusBadRequest, msg)
		return
	}
	saved, err := s.Chains.Save(c)
	if err != nil {
		s.chainError(w, err, "Não foi possível salvar a cadeia.")
		return
	}
	writeJSON(w, http.StatusOK, saved)
}

func (s *Server) createChain(w http.ResponseWriter, r *http.Request) {
	var c chains.Chain
	if !decodeJSON(w, r, &c) {
		return
	}
	c.ID = ""
	s.saveChain(w, c)
}

func (s *Server) updateChain(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, ok := s.Chains.Get(id); !ok {
		writeError(w, http.StatusNotFound, "Cadeia não encontrada.")
		return
	}
	var c chains.Chain
	if !decodeJSON(w, r, &c) {
		return
	}
	c.ID = id
	s.saveChain(w, c)
}

func (s *Server) deleteChain(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, ok := s.Chains.Get(id); !ok {
		writeError(w, http.StatusNotFound, "Cadeia não encontrada.")
		return
	}
	if err := s.Chains.Delete(id); err != nil {
		s.logf("apagando cadeia: %v", err)
		writeError(w, http.StatusInternalServerError, "Não foi possível apagar a cadeia.")
		return
	}
	writeOK(w)
}

func (s *Server) runChain(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, ok := s.Chains.Get(id); !ok {
		writeError(w, http.StatusNotFound, "Cadeia não encontrada.")
		return
	}
	run, err := s.Chains.Run(id)
	if err != nil {
		s.chainError(w, err, "Não foi possível iniciar a cadeia.")
		return
	}
	writeJSON(w, http.StatusOK, run)
}

func (s *Server) chainRuns(w http.ResponseWriter, r *http.Request) {
	limit, ok := intParam(r, "limit")
	if !ok {
		writeError(w, http.StatusBadRequest, "Parâmetro limit inválido.")
		return
	}
	if limit == 0 || limit > 200 {
		limit = 50
	}
	out := s.Store.ChainRuns(r.URL.Query().Get("chain"), limit)
	if out == nil {
		out = []store.ChainRun{}
	}
	writeJSON(w, http.StatusOK, out)
}
