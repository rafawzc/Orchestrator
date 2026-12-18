package store

func (s *Store) SaveChainRun(c ChainRun) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c.Error = cleanText(c.Error, maxNoteLen)
	next := make([]ChainRun, 0, len(s.chainRuns)+1)
	found := false
	for _, old := range s.chainRuns {
		if old.ID == c.ID {
			next = append(next, c)
			found = true
		} else {
			next = append(next, old)
		}
	}
	if !found {
		next = append(next, c)
	}
	s.chainRuns = next
	s.markDirty("chain_runs.json")
}

func (s *Store) ChainRuns(chainID string, limit int) []ChainRun {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var out []ChainRun
	for i := len(s.chainRuns) - 1; i >= 0 && (limit <= 0 || len(out) < limit); i-- {
		if chainID == "" || s.chainRuns[i].ChainID == chainID {
			out = append(out, s.chainRuns[i])
		}
	}
	return out
}
