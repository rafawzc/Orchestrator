package store

func (s *Store) RaiseAlert(a Alert) Alert {
	s.mu.Lock()
	defer s.mu.Unlock()
	a.ID = s.id()
	a.TS = s.now()
	a.Title = cleanText(a.Title, maxTitleLen)
	a.Detail = cleanText(a.Detail, maxDetailLen)
	s.alerts = append(s.alerts, a)
	s.markDirty("alerts.json")
	return a
}

func (s *Store) Alerts() []Alert {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]Alert, len(s.alerts))
	for i := range s.alerts {
		out[len(s.alerts)-1-i] = s.alerts[i]
	}
	return out
}

// AckAlert marca um alerta (id>0) ou todos (id==0) como vistos.
func (s *Store) AckAlert(id int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := make([]Alert, len(s.alerts))
	for i, a := range s.alerts {
		if id == 0 || a.ID == id {
			a.Acked = true
		}
		next[i] = a
	}
	s.alerts = next
	s.markDirty("alerts.json")
}
