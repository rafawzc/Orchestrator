package web

import (
	"math"
	"net/http"
	"path/filepath"
	"runtime"
	"time"
)

const maxHourlyCost = 1_000_000

type SystemInfo struct {
	Version              string    `json:"version"`
	StartedAt            time.Time `json:"started_at"`
	UptimeSeconds        int64     `json:"uptime_seconds"`
	AHKFound             bool      `json:"ahk_found"`
	AHKName              string    `json:"ahk_name"`
	Bots                 int       `json:"bots"`
	Running              int       `json:"running"`
	DetailRetentionHours int       `json:"detail_retention_hours"`
	StatsDays            int       `json:"stats_days"`
	HourlyCost           float64   `json:"hourly_cost"`
	MemoryMB             float64   `json:"memory_mb"`
	InboxRetentionDays   int       `json:"inbox_retention_days"`
	PersistError         string    `json:"persist_error"`  // vazio = tudo gravado em disco
	ConfigWarning        string    `json:"config_warning"` // vazio = configuração lida sem problemas
}

func (s *Server) systemInfo() SystemInfo {
	cfg := s.config()
	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)
	info := SystemInfo{
		Version: s.Version, StartedAt: s.started, UptimeSeconds: int64(time.Since(s.started).Seconds()),
		Bots: len(s.Catalog.List()), Running: len(s.Runner.Running()),
		DetailRetentionHours: cfg.DetailRetentionHours, StatsDays: cfg.AggregateRetentionDays,
		HourlyCost: cfg.HourlyCost, MemoryMB: math.Round(float64(mem.Sys)/(1<<20)*10) / 10,
		InboxRetentionDays: cfg.InboxRetentionDays, PersistError: s.Store.PersistError(), ConfigWarning: s.ConfigWarning,
	}
	if ahk := s.Runner.AHKPath(); ahk != "" {
		info.AHKFound, info.AHKName = true, filepath.Base(ahk)
	}
	return info
}

func (s *Server) system(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, s.systemInfo())
}

func (s *Server) systemSettings(w http.ResponseWriter, r *http.Request) {
	var in struct {
		HourlyCost *float64 `json:"hourly_cost"`
	}
	if !decodeJSON(w, r, &in) {
		return
	}
	if in.HourlyCost == nil || math.IsNaN(*in.HourlyCost) || *in.HourlyCost < 0 || *in.HourlyCost > maxHourlyCost {
		writeError(w, http.StatusBadRequest, "hourly_cost deve ser um número entre 0 e 1.000.000.")
		return
	}
	s.cfgMu.Lock()
	next := s.Config
	next.HourlyCost = *in.HourlyCost
	err := next.Save()
	if err == nil {
		s.Config = next
	}
	s.cfgMu.Unlock()
	if err != nil {
		s.logf("salvando configuração: %v", err)
		writeError(w, http.StatusInternalServerError, "Não foi possível salvar a configuração.")
		return
	}
	writeJSON(w, http.StatusOK, s.systemInfo())
}

func (s *Server) shutdown(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusAccepted, map[string]bool{"ok": true})
	if s.Deps.Shutdown != nil {
		go s.Deps.Shutdown()
	}
}
