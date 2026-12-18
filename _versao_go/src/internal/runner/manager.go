// Package runner inicia, acompanha e encerra os processos dos bots.
package runner

import (
	"errors"
	"fmt"
	"os/exec"
	"sync"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/config"
	"orchestrator/internal/store"
)

var (
	ErrAlreadyRunning = errors.New("o bot já está em execução")
	ErrNotRunning     = errors.New("o bot não está em execução")
	ErrUnknownBot     = errors.New("bot não encontrado")
	ErrShuttingDown   = errors.New("o orquestrador está encerrando")
	ErrStopTimeout    = errors.New("o bot não fechou a tempo")
)

// InfraError indica falha de infraestrutura ao iniciar o bot (programa ausente,
// pasta inacessível...). Msg é segura para a interface: não contém caminhos absolutos.
type InfraError struct{ Msg string }

func (e *InfraError) Error() string { return e.Msg }

func infraf(format string, args ...any) *InfraError {
	return &InfraError{Msg: fmt.Sprintf(format, args...)}
}

const (
	flushEvery    = 300 * time.Millisecond
	flushMaxLines = 50
	stopGrace     = 3 * time.Second // espera pelo encerramento gracioso antes de forçar
	maxLineBytes  = 64 * 1024       // acima disso o resto da mesma linha é descartado
	maxLogsPerRun = 20000           // logs de texto guardados por execução
)

// Publisher recebe eventos para a interface ao vivo.
type Publisher interface {
	Publish(kind string, data any)
}

// Lookup encontra um bot pelo id no catálogo atual.
type Lookup func(id string) (bots.Bot, bool)

type StartOptions struct {
	Trigger    string
	ChainRunID string
	OutputDir  string // vazio = outbox do próprio bot
}

type run struct {
	mu          sync.Mutex
	bot         bots.Bot
	exec        store.Execution
	cmd         *exec.Cmd
	started     time.Time
	lastBeat    time.Time
	beatAlerted bool
	items       int64
	itemsFailed int64
	stopReq     bool
	timedOut    bool
	logCount    int
	logLimitHit bool
	itemsCapped bool
	doneSignal  *message
	done        chan struct{}
}

type Manager struct {
	cfg    config.Config
	st     *store.Store
	pub    Publisher
	lookup Lookup
	now    func() time.Time

	// Logf recebe diagnósticos técnicos (com detalhes que não vão para a interface). Opcional.
	Logf func(format string, args ...any)

	maxLogs int // limite de logs de texto por execução

	mu       sync.Mutex
	running  map[string]*run
	stopping bool // StopAll já foi chamado: não aceita novas execuções
}

func New(cfg config.Config, st *store.Store, pub Publisher, lookup Lookup) *Manager {
	return &Manager{cfg: cfg, st: st, pub: pub, lookup: lookup, now: time.Now, maxLogs: maxLogsPerRun, running: map[string]*run{}}
}

// Running devolve os ids em execução e o id da execução de cada um.
func (m *Manager) Running() map[string]store.Execution {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make(map[string]store.Execution, len(m.running))
	for id, r := range m.running {
		r.mu.Lock()
		e := r.exec
		e.Items, e.ItemsFailed = r.items, r.itemsFailed
		r.mu.Unlock()
		out[id] = e
	}
	return out
}

// LastBeat devolve o horário do último ORCH_HEARTBEAT do bot (zero se nunca enviou).
func (m *Manager) LastBeat(botID string) time.Time {
	m.mu.Lock()
	r := m.running[botID]
	m.mu.Unlock()
	if r == nil {
		return time.Time{}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.lastBeat
}

// Start inicia o bot e devolve a execução e um canal fechado quando ela termina.
// Erros de infraestrutura (programa ausente etc.) vêm como *InfraError.
func (m *Manager) Start(botID string, opt StartOptions) (store.Execution, <-chan struct{}, error) {
	bot, ok := m.lookup(botID)
	if !ok {
		return store.Execution{}, nil, ErrUnknownBot
	}
	trigger := opt.Trigger
	if trigger == "" {
		trigger = "manual"
	}
	m.mu.Lock()
	if m.stopping {
		m.mu.Unlock()
		return store.Execution{}, nil, ErrShuttingDown
	}
	if _, busy := m.running[botID]; busy {
		m.mu.Unlock()
		return store.Execution{}, nil, ErrAlreadyRunning
	}
	r := &run{bot: bot, done: make(chan struct{})}
	// A execução já existe quando o lugar é reservado: Running() e Stop() nunca veem uma run vazia.
	r.exec = m.st.StartExecution(store.Execution{BotID: bot.ID, BotName: bot.Name, Trigger: trigger, ChainRunID: opt.ChainRunID})
	m.running[botID] = r
	m.mu.Unlock()

	e, err := m.spawn(r, opt)
	if err != nil {
		m.mu.Lock()
		delete(m.running, botID)
		m.mu.Unlock()
		close(r.done)
		return e, r.done, err
	}
	return e, r.done, nil
}

// Stop pede para o bot fechar.
func (m *Manager) Stop(botID string) error {
	m.mu.Lock()
	r := m.running[botID]
	m.mu.Unlock()
	if r == nil {
		return ErrNotRunning
	}
	r.mu.Lock()
	r.stopReq = true
	e := r.exec
	r.mu.Unlock()
	m.log(e, "WARN", "Parada pedida pelo operador")
	go m.terminate(r)
	return nil
}

// Restart para o bot (se estiver rodando) e inicia de novo.
func (m *Manager) Restart(botID string) (store.Execution, error) {
	m.mu.Lock()
	r := m.running[botID]
	m.mu.Unlock()
	if r != nil {
		_ = m.Stop(botID)
		select {
		case <-r.done:
		case <-time.After(stopGrace + 5*time.Second):
			return store.Execution{}, ErrStopTimeout
		}
	}
	e, _, err := m.Start(botID, StartOptions{Trigger: "restart"})
	return e, err
}

// Watch verifica tempo limite e falta de sinal. Chamado periodicamente.
func (m *Manager) Watch() {
	now := m.now()
	tolerance := time.Duration(m.cfg.HeartbeatToleranceSec) * time.Second
	m.mu.Lock()
	list := make([]*run, 0, len(m.running))
	for _, r := range m.running {
		list = append(list, r)
	}
	m.mu.Unlock()
	for _, r := range list {
		r.mu.Lock()
		if r.cmd == nil {
			r.mu.Unlock()
			continue
		}
		e, bot := r.exec, r.bot
		limit := time.Duration(bot.TimeoutSec) * time.Second
		expired := limit > 0 && !r.timedOut && !r.stopReq && now.Sub(r.started) > limit
		if expired {
			r.timedOut = true
		}
		silent := !r.lastBeat.IsZero() && !r.beatAlerted && now.Sub(r.lastBeat) > tolerance
		if silent {
			r.beatAlerted = true
		}
		r.mu.Unlock()
		if expired {
			m.log(e, "ERROR", fmt.Sprintf("Tempo limite de %s atingido; encerrando", formatDuration(limit.Milliseconds())))
			go m.terminate(r)
		}
		if silent {
			a := m.st.RaiseAlert(store.Alert{BotID: e.BotID, Kind: "heartbeat", Title: e.BotName + " sem sinal de vida", Detail: "Nenhum heartbeat há mais de " + formatDuration(tolerance.Milliseconds())})
			m.pub.Publish("alert", a)
		}
	}
}

// StopAll encerra todos os bots (usado ao fechar o orquestrador).
func (m *Manager) StopAll() {
	m.mu.Lock()
	m.stopping = true
	ids := make([]string, 0, len(m.running))
	for id := range m.running {
		ids = append(ids, id)
	}
	m.mu.Unlock()
	for _, id := range ids {
		_ = m.Stop(id)
	}
}

func (m *Manager) log(e store.Execution, level, msg string) {
	for _, l := range m.st.AddLogs([]store.LogEntry{{BotID: e.BotID, ExecID: e.ID, Level: level, Msg: msg, Source: "orchestrator", TS: m.now()}}) {
		m.pub.Publish("log", l)
	}
}

func (m *Manager) logf(format string, args ...any) {
	if m.Logf != nil {
		m.Logf(format, args...)
	}
}

func (m *Manager) publishStatus(e store.Execution) {
	m.pub.Publish("execution", e)
}
