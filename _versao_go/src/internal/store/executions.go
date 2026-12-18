package store

import (
	"sort"
	"time"
)

const (
	defaultExecLimit = 200
	maxExecLimit     = 1000
)

func (s *Store) StartExecution(e Execution) Execution {
	s.mu.Lock()
	defer s.mu.Unlock()
	e.ID = s.id()
	if e.StartedAt.IsZero() {
		e.StartedAt = s.now()
	}
	if e.Status == "" {
		e.Status = StatusRunning
	}
	e.Note = cleanText(e.Note, maxNoteLen)
	s.execs[e.ID] = e
	s.markDirty("executions.json")
	return e
}

// UpdateExecution aplica fn sobre uma cópia e guarda o resultado.
func (s *Store) UpdateExecution(id int64, fn func(Execution) Execution) (Execution, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.execs[id]
	if !ok {
		return Execution{}, false
	}
	e = fn(e)
	e.Note = cleanText(e.Note, maxNoteLen)
	s.execs[id] = e
	s.markDirty("executions.json")
	return e, true
}

// FinishExecution grava o estado final e soma no resumo do dia.
func (s *Store) FinishExecution(e Execution) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e.EndedAt == nil {
		t := s.now()
		e.EndedAt = &t
	}
	e.Note = cleanText(e.Note, maxNoteLen)
	s.execs[e.ID] = e
	s.addStatLocked(e)
	s.markDirty("executions.json", "stats.json")
}

// addStatLocked soma a execução no resumo do dia em que ela começou.
func (s *Store) addStatLocked(e Execution) {
	day := e.StartedAt.In(time.Local).Format(dayLayout)
	if s.stats[day] == nil {
		s.stats[day] = map[string]DayStat{}
	}
	s.stats[day][e.BotID] = s.stats[day][e.BotID].Add(statOf(e))
}

func statOf(e Execution) DayStat {
	d := DayStat{Runs: 1, Items: e.Items, ItemsFailed: e.ItemsFailed, RuntimeMs: e.DurationMs}
	switch e.Status {
	case StatusSuccess:
		d.Success = 1
	case StatusTimeout:
		d.Timeout = 1
	case StatusStopped:
		d.Stopped = 1
	case StatusInterrupted:
		d.Interrupted = 1
	default:
		d.Failed = 1
	}
	if e.GainKind == GainMeasured {
		d.MinutesMeasured = e.MinutesSaved
	} else {
		d.MinutesEstimated = e.MinutesSaved
	}
	return d
}

func (s *Store) Execution(id int64) (Execution, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	e, ok := s.execs[id]
	return e, ok
}

// Executions devolve as execuções mais recentes primeiro.
func (s *Store) Executions(botID string, limit int) []Execution {
	if limit <= 0 {
		limit = defaultExecLimit
	}
	limit = min(limit, maxExecLimit)
	s.mu.RLock()
	out := make([]Execution, 0, len(s.execs))
	for _, e := range s.execs {
		if botID == "" || e.BotID == botID {
			out = append(out, e)
		}
	}
	s.mu.RUnlock()
	sort.Slice(out, func(i, j int) bool { return out[i].ID > out[j].ID })
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

func (s *Store) LastExecution(botID string) (Execution, bool) {
	list := s.Executions(botID, 1)
	if len(list) == 0 {
		return Execution{}, false
	}
	return list[0], true
}

// Stats devolve uma cópia do resumo dia -> bot -> DayStat.
func (s *Store) Stats() map[string]map[string]DayStat {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make(map[string]map[string]DayStat, len(s.stats))
	for day, bots := range s.stats {
		cp := make(map[string]DayStat, len(bots))
		for b, st := range bots {
			cp[b] = st
		}
		out[day] = cp
	}
	return out
}
