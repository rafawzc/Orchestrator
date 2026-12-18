package store

import "time"

// Prune apaga detalhes mais velhos que a retenção e resumos além dos dias configurados.
func (s *Store) Prune() {
	s.mu.Lock()
	s.pruneLocked()
	s.markAllDirtyLocked()
	s.scheduleLocked()
	s.mu.Unlock()
	s.pruneFiles()
}

func (s *Store) pruneLocked() {
	now := s.now()
	cutoff := now.Add(-s.detailTTL)
	keep := s.logs[:0:0]
	for _, l := range s.logs {
		if l.TS.After(cutoff) {
			keep = append(keep, l)
		}
	}
	s.logs = keep
	for id, e := range s.execs {
		if e.Status != StatusRunning && e.StartedAt.Before(cutoff) {
			delete(s.execs, id)
		}
	}
	alerts := s.alerts[:0:0]
	for _, a := range s.alerts {
		if a.TS.After(cutoff) {
			alerts = append(alerts, a)
		}
	}
	s.alerts = alerts
	runs := s.chainRuns[:0:0]
	for _, c := range s.chainRuns {
		if c.Status == StatusRunning || c.StartedAt.After(cutoff) {
			runs = append(runs, c)
		}
	}
	s.chainRuns = runs
	s.pruneStateLocked(cutoff)
	oldest := now.In(time.Local).AddDate(0, 0, -(s.statsDays - 1)).Format(dayLayout)
	for day := range s.stats {
		if day < oldest {
			delete(s.stats, day)
		}
	}
}
