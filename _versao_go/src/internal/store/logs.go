package store

import (
	"strings"

	"orchestrator/internal/redact"
)

// AddLogs mascara, numera e guarda as linhas. Devolve as linhas guardadas.
func (s *Store) AddLogs(items []LogEntry) []LogEntry {
	if len(items) == 0 {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]LogEntry, 0, len(items))
	for _, it := range items {
		it.ID = s.logID()
		if it.TS.IsZero() {
			it.TS = s.now()
		}
		it.Level = normalizeLevel(it.Level)
		it.Msg = truncate(redact.Text(it.Msg), maxMessageLen)
		out = append(out, it)
	}
	s.logs = append(s.logs, out...)
	// Corta em bloco (110% -> 100%) em vez de copiar a cada inserção.
	if len(s.logs) > s.maxLogs+s.maxLogs/10 {
		s.logs = append([]LogEntry(nil), s.logs[len(s.logs)-s.maxLogs:]...)
	}
	hour := s.now().Format(logFileLayout)
	for _, e := range out {
		s.pending = append(s.pending, pendingLog{hour: hour, entry: e})
	}
	s.scheduleLocked()
	return out
}

func (s *Store) Logs(q LogQuery) []LogEntry {
	if q.Limit <= 0 || q.Limit > 2000 {
		q.Limit = 500
	}
	text := strings.ToLower(strings.TrimSpace(q.Text))
	level := strings.ToUpper(strings.TrimSpace(q.Level))
	s.mu.RLock()
	defer s.mu.RUnlock()
	var out []LogEntry
	for i := len(s.logs) - 1; i >= 0 && len(out) < q.Limit; i-- {
		l := s.logs[i]
		if l.ID <= q.SinceID {
			break
		}
		if (q.BotID != "" && l.BotID != q.BotID) || (q.ExecID != 0 && l.ExecID != q.ExecID) {
			continue
		}
		if level != "" && l.Level != level {
			continue
		}
		if text != "" && !strings.Contains(strings.ToLower(l.Msg), text) {
			continue
		}
		out = append(out, l)
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

func normalizeLevel(l string) string {
	switch strings.ToUpper(strings.TrimSpace(l)) {
	case "DEBUG":
		return "DEBUG"
	case "WARN", "WARNING":
		return "WARN"
	case "ERROR", "ERRO", "FATAL":
		return "ERROR"
	default:
		return "INFO"
	}
}
