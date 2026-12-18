package web

import (
	"errors"
	"net/http"
	"path/filepath"
	"strconv"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
)

const (
	maxMinutes    = 100000
	maxTimeoutSec = 7 * 24 * 3600
)

type WeekSummary struct {
	Runs        int64   `json:"runs"`
	SuccessRate float64 `json:"success_rate"`
	Minutes     float64 `json:"minutes"`
	GainMode    string  `json:"gain_mode"`
}

// BotView é o bot como a interface o vê: sem comando e sem caminhos absolutos.
type BotView struct {
	ID             string           `json:"id"`
	Name           string           `json:"name"`
	Description    string           `json:"description"`
	Version        string           `json:"version"`
	Type           string           `json:"type"`
	Path           string           `json:"path"`
	Entry          string           `json:"entry"`
	MinutesSaved   float64          `json:"minutes_saved"`
	MinutesPerItem float64          `json:"minutes_per_item"`
	TimeoutSec     int              `json:"timeout_seconds"`
	CloseOnDone    bool             `json:"close_on_done"`
	Running        bool             `json:"running"`
	Current        *store.Execution `json:"current"`
	Last           *store.Execution `json:"last"`
	LastBeat       *time.Time       `json:"last_beat"`
	Week           WeekSummary      `json:"week"`
}

func (s *Server) botViews(list []bots.Bot) []BotView {
	running := s.Runner.Running()
	week := weekStats(s.Store.Stats(), time.Now())
	out := make([]BotView, 0, len(list))
	for _, b := range list {
		out = append(out, s.botView(b, running, week))
	}
	return out
}

func (s *Server) botView(b bots.Bot, running map[string]store.Execution, week map[string]store.DayStat) BotView {
	v := BotView{
		ID: b.ID, Name: b.Name, Description: b.Description, Version: b.Version, Type: b.Type,
		Path: filepath.Base(b.Path), MinutesSaved: b.MinutesSaved, MinutesPerItem: b.MinutesPerItem,
		TimeoutSec: b.TimeoutSec, CloseOnDone: b.CloseOnDone,
	}
	if b.Entry != "" {
		v.Entry = filepath.Base(b.Entry)
	}
	if cur, ok := running[b.ID]; ok {
		v.Running, v.Current = true, &cur
		if beat := s.Runner.LastBeat(b.ID); !beat.IsZero() {
			v.LastBeat = &beat
		}
	}
	if last, ok := s.Store.LastExecution(b.ID); ok {
		v.Last = &last
	}
	if st, ok := week[b.ID]; ok && st.Runs > 0 {
		v.Week = WeekSummary{Runs: st.Runs, SuccessRate: float64(st.Success) / float64(st.Runs), Minutes: st.MinutesMeasured + st.MinutesEstimated, GainMode: gainMode(st)}
	}
	return v
}

// weekStats soma, por bot, os últimos 7 dias.
func weekStats(stats map[string]map[string]store.DayStat, now time.Time) map[string]store.DayStat {
	out := map[string]store.DayStat{}
	for i := 0; i < 7; i++ {
		day := now.In(time.Local).AddDate(0, 0, -i).Format("2006-01-02")
		for id, st := range stats[day] {
			out[id] = out[id].Add(st)
		}
	}
	return out
}

func (s *Server) overview(w http.ResponseWriter, r *http.Request) {
	days := 7
	if q := r.URL.Query().Get("days"); q != "" {
		n, err := strconv.Atoi(q)
		if err != nil || n < 1 || n > 7 {
			writeError(w, http.StatusBadRequest, "Parâmetro days deve ser de 1 a 7.")
			return
		}
		days = n
	}
	cfg := s.config()
	ov := BuildOverview(s.Store.Stats(), s.Catalog.List(), days, cfg.HourlyCost, time.Now())
	if ov.Bots == nil {
		ov.Bots = []BotGain{}
	}
	if ov.Insights == nil {
		ov.Insights = []string{}
	}
	writeJSON(w, http.StatusOK, ov)
}

func (s *Server) listBots(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.botViews(s.Catalog.List()))
}

func (s *Server) refreshBots(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.botViews(s.Catalog.Refresh()))
}

// runnerError traduz erros do runner para status HTTP sem expor detalhes internos.
func (s *Server) runnerError(w http.ResponseWriter, err error) {
	var infra *runner.InfraError
	switch {
	case errors.Is(err, runner.ErrUnknownBot):
		writeError(w, http.StatusNotFound, "Bot não encontrado.")
	case errors.Is(err, runner.ErrAlreadyRunning):
		writeError(w, http.StatusConflict, "O bot já está em execução.")
	case errors.Is(err, runner.ErrNotRunning):
		writeError(w, http.StatusConflict, "O bot não está em execução.")
	case errors.Is(err, runner.ErrShuttingDown):
		writeError(w, http.StatusServiceUnavailable, "O orquestrador está encerrando.")
	case errors.Is(err, runner.ErrStopTimeout):
		writeError(w, http.StatusGatewayTimeout, "O bot não fechou a tempo.")
	case errors.As(err, &infra):
		writeError(w, http.StatusUnprocessableEntity, infra.Msg)
	default:
		s.logf("erro no runner: %v", err)
		writeError(w, http.StatusInternalServerError, "Não foi possível executar a ação; veja os logs do bot.")
	}
}

func (s *Server) startBot(w http.ResponseWriter, r *http.Request) {
	e, _, err := s.Runner.Start(r.PathValue("id"), runner.StartOptions{Trigger: "manual"})
	if err != nil {
		s.runnerError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]store.Execution{"execution": e})
}

func (s *Server) stopBot(w http.ResponseWriter, r *http.Request) {
	if err := s.Runner.Stop(r.PathValue("id")); err != nil {
		s.runnerError(w, err)
		return
	}
	writeOK(w)
}

func (s *Server) restartBot(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, ok := s.Catalog.Lookup(id); !ok {
		s.runnerError(w, runner.ErrUnknownBot)
		return
	}
	e, err := s.Runner.Restart(id)
	if err != nil {
		s.runnerError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]store.Execution{"execution": e})
}

func validSettings(in bots.Settings) bool {
	for _, p := range []*float64{in.MinutesSaved, in.MinutesPerItem} {
		if p != nil && (*p < 0 || *p > maxMinutes) {
			return false
		}
	}
	return in.TimeoutSec == nil || (*in.TimeoutSec >= 0 && *in.TimeoutSec <= maxTimeoutSec)
}

func (s *Server) botSettings(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, ok := s.Catalog.Lookup(id); !ok {
		writeError(w, http.StatusNotFound, "Bot não encontrado.")
		return
	}
	var in bots.Settings
	if !decodeJSON(w, r, &in) {
		return
	}
	if !validSettings(in) {
		writeError(w, http.StatusBadRequest, "Valores fora do permitido (minutos ≥ 0; tempo limite de 0 a 7 dias, 0 = sem limite).")
		return
	}
	merged := s.Catalog.SettingsFor(id)
	if in.MinutesSaved != nil {
		merged.MinutesSaved = in.MinutesSaved
	}
	if in.MinutesPerItem != nil {
		merged.MinutesPerItem = in.MinutesPerItem
	}
	if in.TimeoutSec != nil {
		merged.TimeoutSec = in.TimeoutSec
	}
	if err := s.Catalog.SaveSettings(id, merged); err != nil {
		s.logf("salvando ajustes do bot %s: %v", id, err)
		writeError(w, http.StatusInternalServerError, "Não foi possível salvar os ajustes.")
		return
	}
	b, _ := s.Catalog.Lookup(id)
	writeJSON(w, http.StatusOK, s.botView(b, s.Runner.Running(), weekStats(s.Store.Stats(), time.Now())))
}
