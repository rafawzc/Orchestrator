// Package store guarda logs, execuções, alertas e resumos em arquivos JSON
// dentro de data/. Detalhes vivem pouco (padrão 24h); resumos diários, 7 dias.
package store

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"orchestrator/internal/config"
)

const (
	defaultMaxLogs  = 100_000
	maxMessageLen   = 2000
	maxNoteLen      = 500
	maxTitleLen     = 200
	maxDetailLen    = 500
	defaultDebounce = time.Second
	dayLayout       = "2006-01-02"
	logFileLayout   = "20060102-15"
)

type Store struct {
	mu        sync.RWMutex
	dir       string
	detailTTL time.Duration
	statsDays int
	now       func() time.Time
	maxLogs   int
	debounce  time.Duration
	logfFn    func(format string, args ...any)

	nextID    int64 // próximo ID de execução/alerta
	nextLogID int64 // próximo ID de log
	logs      []LogEntry
	execs     map[int64]Execution
	alerts    []Alert
	stats     map[string]map[string]DayStat // dia -> bot -> resumo
	chainRuns []ChainRun
	botState  map[string]map[string]stateValue

	// persistência adiada: dirty/pending/timer/closed seguem s.mu.
	dirty   map[string]bool
	pending []pendingLog
	timer   *time.Timer
	closed  bool
	// dropped conta gravações perdidas (excesso de pending e sobras ao fechar).
	dropped      int
	dropReported bool

	// ioMu serializa o acesso a disco (lock order: ioMu antes de mu).
	ioMu sync.Mutex
	lw   *logWriter

	errMu  sync.Mutex
	errs   map[string]persistErr
	errSeq int64

	// writeFile grava um JSON de forma atômica; os testes trocam por uma falha.
	writeFile func(path string, raw []byte) error
}

// Options configura o Store; Now pode ser trocado nos testes.
type Options struct {
	Dir       string
	DetailTTL time.Duration
	StatsDays int
	Now       func() time.Time
	// Logf recebe erros de persistência e de leitura (pode ser nil).
	Logf func(format string, args ...any)
	// Debounce é a espera antes de gravar JSONs e logs em disco (padrão 1 s).
	Debounce time.Duration
	// MaxLogs é o limite de linhas de log em memória (padrão 100 mil).
	MaxLogs int
}

func Open(o Options) (*Store, error) {
	if o.Now == nil {
		o.Now = time.Now
	}
	if o.Debounce <= 0 {
		o.Debounce = defaultDebounce
	}
	if o.MaxLogs <= 0 {
		o.MaxLogs = defaultMaxLogs
	}
	s := &Store{
		dir:       o.Dir,
		detailTTL: o.DetailTTL,
		statsDays: o.StatsDays,
		now:       o.Now,
		maxLogs:   o.MaxLogs,
		debounce:  o.Debounce,
		logfFn:    o.Logf,
		nextID:    1,
		nextLogID: 1,
		writeFile: config.WriteFileAtomic,
		execs:     map[int64]Execution{},
		dirty:     map[string]bool{},
		errs:      map[string]persistErr{},
	}
	if err := os.MkdirAll(filepath.Join(s.dir, "logs"), dirPerm); err != nil {
		return nil, fmt.Errorf("criando pasta de dados: %w", err)
	}
	if err := os.Chmod(s.dir, dirPerm); err != nil {
		s.logf("ajustando permissão da pasta de dados: %v", err)
	}
	if err := s.load(); err != nil {
		return nil, err
	}
	s.loadLogs()
	for _, l := range s.logs {
		s.nextLogID = max(s.nextLogID, l.ID+1)
	}
	s.pruneLocked()
	s.markAllDirtyLocked()
	if err := s.flush(); err != nil {
		s.logf("gravação inicial: %v", err)
	}
	s.pruneFiles()
	return s, nil
}

// load lê os JSONs, recupera execuções interrompidas e acerta o contador de IDs.
func (s *Store) load() error {
	execList, err := loadJSON[[]Execution](s, "executions.json")
	if err != nil {
		return err
	}
	if s.alerts, err = loadJSON[[]Alert](s, "alerts.json"); err != nil {
		return err
	}
	if s.stats, err = loadJSON[map[string]map[string]DayStat](s, "stats.json"); err != nil {
		return err
	}
	if s.chainRuns, err = loadJSON[[]ChainRun](s, "chain_runs.json"); err != nil {
		return err
	}
	if s.botState, err = loadJSON[map[string]map[string]stateValue](s, "bot_state.json"); err != nil {
		return err
	}
	m, err := loadJSON[meta](s, metaFile)
	if err != nil {
		return err
	}
	if s.stats == nil {
		s.stats = map[string]map[string]DayStat{}
	}
	if s.botState == nil {
		s.botState = map[string]map[string]stateValue{}
	}
	for _, e := range execList {
		if e.Status == StatusRunning {
			e.Status = StatusInterrupted
			e.Note = "orquestrador foi fechado durante a execução"
			s.addStatLocked(e)
		}
		s.execs[e.ID] = e
	}
	for i, c := range s.chainRuns {
		if c.Status == StatusRunning {
			s.chainRuns[i].Status = StatusInterrupted
		}
	}
	// meta antigo só tinha next_id (contador único): vale para os dois.
	if m.NextLogID == 0 {
		m.NextLogID = m.NextID
	}
	s.nextLogID = max(m.NextLogID, 1)
	maxID := m.NextID - 1
	for id := range s.execs {
		maxID = max(maxID, id)
	}
	for _, a := range s.alerts {
		maxID = max(maxID, a.ID)
	}
	s.nextID = max(maxID+1, 1)
	return nil
}

// id entrega o próximo ID de execução ou alerta (com s.mu).
func (s *Store) id() int64 {
	v := s.nextID
	s.nextID++
	s.dirty[metaFile] = true
	return v
}

// logID entrega o próximo ID de log (com s.mu).
func (s *Store) logID() int64 {
	v := s.nextLogID
	s.nextLogID++
	s.dirty[metaFile] = true
	return v
}
