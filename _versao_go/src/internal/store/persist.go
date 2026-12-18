package store

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

const (
	dirPerm  = 0o700
	filePerm = 0o600

	// maxPendingLogs limita as linhas à espera de gravação quando o disco falha.
	maxPendingLogs = 10_000

	metaFile      = "meta.json"
	corruptSuffix = ".corrompido"
)

// pendingLog é uma linha de log esperando para ir ao arquivo da sua hora.
type pendingLog struct {
	hour  string
	entry LogEntry
}

// logWriter é o arquivo .jsonl da hora corrente, com buffer. Só é tocado com ioMu.
type logWriter struct {
	hour string
	f    *os.File
	w    *bufio.Writer
}

type persistErr struct {
	msg string
	seq int64
}

func (s *Store) logf(format string, args ...any) {
	if s.logfFn != nil {
		s.logfFn(format, args...)
	}
}

// markDirty (com s.mu) marca um JSON para ser regravado e agenda a gravação.
func (s *Store) markDirty(names ...string) {
	for _, n := range names {
		s.dirty[n] = true
	}
	s.scheduleLocked()
}

// scheduleLocked (com s.mu) agenda um flush adiado, no máximo um por vez.
func (s *Store) scheduleLocked() {
	if s.closed || s.timer != nil {
		return
	}
	s.timer = time.AfterFunc(s.debounce, func() {
		s.mu.Lock()
		s.timer = nil
		s.mu.Unlock()
		s.flush()
	})
}

// PersistError devolve o último erro de gravação em disco ("" se está tudo bem).
func (s *Store) PersistError() string {
	s.errMu.Lock()
	defer s.errMu.Unlock()
	var last persistErr
	for _, e := range s.errs {
		if e.seq > last.seq {
			last = e
		}
	}
	return last.msg
}

func (s *Store) setErr(name string, err error) {
	s.errMu.Lock()
	if err == nil {
		delete(s.errs, name)
		s.errMu.Unlock()
		return
	}
	s.errSeq++
	msg := fmt.Sprintf("gravando %s: %v", name, err)
	changed := s.errs[name].msg != msg
	s.errs[name] = persistErr{msg: msg, seq: s.errSeq}
	s.errMu.Unlock()
	if changed { // evita um log por tentativa enquanto o erro persiste
		s.logf("%s", msg)
	}
}

// snapshotLocked (com s.mu) serializa um JSON; só memória, sem disco.
func (s *Store) snapshotLocked(name string) ([]byte, error) {
	switch name {
	case "executions.json":
		list := make([]Execution, 0, len(s.execs))
		for _, e := range s.execs {
			list = append(list, e)
		}
		sort.Slice(list, func(i, j int) bool { return list[i].ID < list[j].ID })
		return json.Marshal(list)
	case "alerts.json":
		return json.Marshal(s.alerts)
	case "stats.json":
		return json.Marshal(s.stats)
	case "chain_runs.json":
		return json.Marshal(s.chainRuns)
	case "bot_state.json":
		return json.Marshal(s.botState)
	case metaFile:
		return json.Marshal(meta{NextID: s.nextID, NextLogID: s.nextLogID})
	}
	return nil, fmt.Errorf("arquivo desconhecido %s", name)
}

// meta guarda os contadores de ID. Versões antigas só tinham next_id.
type meta struct {
	NextID    int64 `json:"next_id"`
	NextLogID int64 `json:"next_log_id"`
}

// flush grava o que está pendente. Serializa na memória sob s.mu e faz todo o
// I/O fora dele (só sob ioMu). Devolve o primeiro erro.
func (s *Store) flush() error {
	s.ioMu.Lock()
	defer s.ioMu.Unlock()

	s.mu.Lock()
	payload := make(map[string][]byte, len(s.dirty))
	var first error
	for name := range s.dirty {
		raw, err := s.snapshotLocked(name)
		if err != nil {
			s.setErr(name, err)
			first = firstErr(first, err)
			continue
		}
		payload[name] = raw
	}
	s.dirty = map[string]bool{}
	batch := s.pending
	s.pending = nil
	s.mu.Unlock()

	next, err := s.writeLogs(batch)
	first = firstErr(first, err)
	var failed []string
	for name, raw := range payload {
		err := s.writeFile(filepath.Join(s.dir, name), raw)
		s.setErr(name, err)
		if err != nil {
			failed = append(failed, name)
		}
		first = firstErr(first, err)
	}
	if len(failed) > 0 || next < len(batch) {
		s.mu.Lock()
		s.requeueLocked(failed, batch[next:])
		s.mu.Unlock()
	}
	return first
}

// requeueLocked (com s.mu) devolve ao início da fila o que não foi gravado.
// O que passar de maxPendingLogs é descartado (os mais antigos) e contado.
func (s *Store) requeueLocked(names []string, rest []pendingLog) {
	for _, n := range names {
		s.dirty[n] = true
	}
	if len(rest) > 0 {
		merged := make([]pendingLog, 0, len(rest)+len(s.pending))
		merged = append(append(merged, rest...), s.pending...)
		if over := len(merged) - maxPendingLogs; over > 0 {
			merged = merged[over:]
			s.dropped += over
			s.setErr("logs (descartes)", fmt.Errorf("%d linhas de log descartadas por falha de disco", s.dropped))
		}
		s.pending = merged
	}
	s.scheduleLocked()
}

func firstErr(a, b error) error {
	if a != nil {
		return a
	}
	return b
}

// writeLogs (com ioMu) escreve no arquivo da hora de cada linha, fechando e
// abrindo o arquivo ao virar a hora. Devolve o índice da primeira linha que
// não tem certeza de estar em disco (len(batch) se todas foram), para o
// chamador reenfileirar batch[next:].
func (s *Store) writeLogs(batch []pendingLog) (int, error) {
	if len(batch) == 0 {
		return 0, nil
	}
	segStart := 0 // primeira linha do arquivo aberto agora
	for i, p := range batch {
		if s.lw == nil || s.lw.hour != p.hour {
			if err := s.closeLogWriter(); err != nil {
				s.setErr("logs", err)
				return segStart, err
			}
			if err := s.openLogWriter(p.hour); err != nil {
				s.setErr("logs", err)
				return i, err
			}
			segStart = i
		}
		if err := json.NewEncoder(s.lw.w).Encode(p.entry); err != nil {
			s.setErr("logs", err)
			return segStart, err
		}
	}
	if err := s.lw.w.Flush(); err != nil {
		s.setErr("logs", err)
		return segStart, err
	}
	s.setErr("logs", nil)
	s.setErr("logs (descartes)", nil)
	return len(batch), nil
}

func (s *Store) openLogWriter(hour string) error {
	dir := filepath.Join(s.dir, "logs")
	if err := os.MkdirAll(dir, dirPerm); err != nil {
		return err
	}
	f, err := os.OpenFile(filepath.Join(dir, hour+".jsonl"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, filePerm)
	if err != nil {
		s.lw = nil
		return err
	}
	s.lw = &logWriter{hour: hour, f: f, w: bufio.NewWriterSize(f, 32*1024)}
	return nil
}

func (s *Store) closeLogWriter() error {
	if s.lw == nil {
		return nil
	}
	err := s.lw.w.Flush()
	if cerr := s.lw.f.Close(); err == nil {
		err = cerr
	}
	s.lw = nil
	return err
}

// Close grava tudo o que está pendente e fecha o arquivo de log.
// Pode ser chamado mais de uma vez.
func (s *Store) Close() error {
	s.mu.Lock()
	if s.timer != nil {
		s.timer.Stop()
		s.timer = nil
	}
	s.closed = true
	s.markAllDirtyLocked()
	s.mu.Unlock()
	err := s.flush()
	s.ioMu.Lock()
	err = firstErr(err, s.closeLogWriter())
	s.ioMu.Unlock()
	s.reportDropped()
	return err
}

// reportDropped registra uma única vez quantas gravações foram perdidas: as
// descartadas pelo teto e o que ainda sobrou pendente depois do último flush.
func (s *Store) reportDropped() {
	s.mu.Lock()
	n := s.dropped + len(s.pending) + len(s.dirty)
	report := n > 0 && !s.dropReported
	if report {
		s.dropReported = true
	}
	s.mu.Unlock()
	if report {
		s.logf("%d gravações descartadas ao fechar (falha de disco)", n)
	}
}

func (s *Store) markAllDirtyLocked() {
	for _, n := range []string{"executions.json", "alerts.json", "stats.json", "chain_runs.json", "bot_state.json", metaFile} {
		s.dirty[n] = true
	}
}

// loadJSON lê name para um valor temporário e só o devolve se for válido.
// Arquivo corrompido vira name.corrompido (para análise) e começa-se do zero.
func loadJSON[T any](s *Store, name string) (T, error) {
	var zero, v T
	path := filepath.Join(s.dir, name)
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) || (err == nil && len(raw) == 0) {
		return zero, nil
	}
	if err != nil {
		return zero, fmt.Errorf("lendo %s: %w", name, err)
	}
	if err := json.Unmarshal(raw, &v); err != nil {
		s.logf("%s corrompido, guardado como %s%s: %v", name, name, corruptSuffix, err)
		if rerr := os.Rename(path, path+corruptSuffix); rerr != nil {
			s.logf("não foi possível guardar %s corrompido: %v", name, rerr)
		} else {
			now := s.now()
			_ = os.Chtimes(path+corruptSuffix, now, now)
		}
		return zero, nil
	}
	return v, nil
}

func (s *Store) loadLogs() {
	files, _ := filepath.Glob(filepath.Join(s.dir, "logs", "*.jsonl"))
	sort.Strings(files)
	cutoff := s.now().Add(-s.detailTTL)
	for _, name := range files {
		if err := os.Chmod(name, filePerm); err != nil {
			s.logf("ajustando permissão de %s: %v", filepath.Base(name), err)
		}
		f, err := os.Open(name)
		if err != nil {
			s.logf("lendo %s: %v", filepath.Base(name), err)
			continue
		}
		sc := bufio.NewScanner(f)
		sc.Buffer(make([]byte, 64*1024), 1024*1024)
		for sc.Scan() {
			var l LogEntry
			if json.Unmarshal(sc.Bytes(), &l) == nil && l.TS.After(cutoff) {
				s.logs = append(s.logs, l)
			}
		}
		f.Close()
	}
	if over := len(s.logs) - s.maxLogs; over > 0 {
		s.logs = append([]LogEntry(nil), s.logs[over:]...)
	}
}

// pruneFiles apaga arquivos vencidos do disco (logs por hora e .corrompido).
func (s *Store) pruneFiles() {
	s.ioMu.Lock()
	defer s.ioMu.Unlock()
	cutoff := s.now().Add(-s.detailTTL)
	files, _ := filepath.Glob(filepath.Join(s.dir, "logs", "*.jsonl"))
	for _, f := range files {
		base := strings.TrimSuffix(filepath.Base(f), ".jsonl")
		hour, err := time.ParseInLocation(logFileLayout, base, time.Local)
		if err != nil || !hour.Add(time.Hour).Before(cutoff) {
			continue
		}
		if s.lw != nil && s.lw.hour == base {
			_ = s.closeLogWriter()
		}
		if err := os.Remove(f); err != nil {
			s.logf("apagando %s: %v", filepath.Base(f), err)
		}
	}
	corrupt, _ := filepath.Glob(filepath.Join(s.dir, "*"+corruptSuffix))
	for _, f := range corrupt {
		if info, err := os.Stat(f); err == nil && s.now().Sub(info.ModTime()) > s.detailTTL {
			if err := os.Remove(f); err != nil {
				s.logf("apagando %s: %v", filepath.Base(f), err)
			}
		}
	}
}
