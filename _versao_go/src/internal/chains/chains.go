// Package chains guarda e executa cadeias de bots (A → B → C).
// A saída (outbox) de cada passo é a pasta de entrada (inbox) do próximo.
package chains

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"orchestrator/internal/config"
	"orchestrator/internal/handoff"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
)

// Limites de uma cadeia.
const (
	MaxNameLen = 80
	MaxSteps   = 50
)

// Estados de um passo que ainda não rodou (os demais vêm do status da execução).
const (
	StepPending = "pending"
	StepSkipped = "skipped"
)

var (
	ErrNotFound       = errors.New("cadeia não encontrada")
	ErrAlreadyRunning = errors.New("esta cadeia já está rodando")
	ErrDuplicateName  = errors.New("já existe uma cadeia com esse nome")
	ErrClosed         = errors.New("o orquestrador está encerrando")
)

// InvalidError indica uma cadeia inválida; Msg é segura para mostrar ao usuário.
type InvalidError struct{ Msg string }

func (e *InvalidError) Error() string { return e.Msg }

type Chain struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Steps       []string `json:"steps"`
	StopOnError bool     `json:"stop_on_error"`
}

func (c Chain) clone() Chain {
	c.Steps = append([]string(nil), c.Steps...)
	return c
}

// Starter é a parte do runner que as cadeias usam.
type Starter interface {
	Start(botID string, opt runner.StartOptions) (store.Execution, <-chan struct{}, error)
}

// Option ajusta o Service na criação.
type Option func(*Service)

// WithClock injeta o relógio (testes).
func WithClock(now func() time.Time) Option { return func(s *Service) { s.now = now } }

// WithExists injeta a checagem de existência de um bot; sem ela, os passos não são conferidos.
func WithExists(exists func(botID string) bool) Option { return func(s *Service) { s.exists = exists } }

type Service struct {
	file       string
	handoffDir string
	st         *store.Store
	starter    Starter
	pub        runner.Publisher
	now        func() time.Time
	exists     func(botID string) bool

	wg sync.WaitGroup

	mu      sync.Mutex
	chains  []Chain
	running map[string]bool
	closed  bool
}

func New(cfg config.Config, st *store.Store, starter Starter, pub runner.Publisher, opts ...Option) (*Service, error) {
	s := &Service{
		file:       filepath.Join(cfg.ConfigDir, "chains.json"),
		handoffDir: cfg.HandoffDir,
		st:         st,
		starter:    starter,
		pub:        pub,
		now:        time.Now,
		running:    map[string]bool{},
	}
	for _, opt := range opts {
		opt(s)
	}
	raw, err := os.ReadFile(s.file)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, fmt.Errorf("lendo chains.json: %w", err)
	}
	var doc struct {
		Chains []Chain `json:"chains"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		return nil, fmt.Errorf("chains.json inválido: %w", err)
	}
	s.chains = doc.Chains
	return s, nil
}

// Close impede que novas cadeias e novos passos comecem. Não espera nada: use Wait.
func (s *Service) Close() {
	s.mu.Lock()
	s.closed = true
	s.mu.Unlock()
}

func (s *Service) isClosed() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closed
}

// Wait espera as cadeias em andamento terminarem (até timeout); false se estourou.
func (s *Service) Wait(timeout time.Duration) bool {
	done := make(chan struct{})
	go func() { s.wg.Wait(); close(done) }()
	select {
	case <-done:
		return true
	case <-time.After(timeout):
		return false
	}
}

func (s *Service) List() []Chain {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Chain, len(s.chains))
	for i, c := range s.chains {
		out[i] = c.clone()
	}
	return out
}

func (s *Service) Get(id string) (Chain, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, c := range s.chains {
		if c.ID == id {
			return c.clone(), true
		}
	}
	return Chain{}, false
}

// validate confere nome, tamanho e (se houver exists) se todos os passos são bots conhecidos.
func (s *Service) validate(c Chain) error {
	switch {
	case c.Name == "" || len(c.Name) > MaxNameLen:
		return &InvalidError{Msg: fmt.Sprintf("Nome da cadeia deve ter de 1 a %d caracteres.", MaxNameLen)}
	case len(c.Steps) == 0 || len(c.Steps) > MaxSteps:
		return &InvalidError{Msg: fmt.Sprintf("A cadeia precisa de 1 a %d bots.", MaxSteps)}
	}
	for _, id := range c.Steps {
		if s.exists != nil && !s.exists(id) {
			return &InvalidError{Msg: "A cadeia usa um bot que não existe."}
		}
	}
	return nil
}

// Save cria (ID vazio) ou atualiza uma cadeia. Nomes são únicos (sem diferenciar maiúsculas).
func (s *Service) Save(c Chain) (Chain, error) {
	c = c.clone()
	c.Name = strings.TrimSpace(c.Name)
	if err := s.validate(c); err != nil {
		return Chain{}, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, other := range s.chains {
		if other.ID != c.ID && strings.EqualFold(other.Name, c.Name) {
			return Chain{}, ErrDuplicateName
		}
	}
	next := make([]Chain, 0, len(s.chains)+1)
	if c.ID == "" {
		c.ID = newID("c")
		next = append(append(next, s.chains...), c)
	} else {
		found := false
		for _, old := range s.chains {
			if old.ID == c.ID {
				old, found = c, true
			}
			next = append(next, old)
		}
		if !found {
			return Chain{}, ErrNotFound
		}
	}
	if err := s.persist(next); err != nil {
		return Chain{}, err
	}
	s.chains = next
	return c.clone(), nil
}

func (s *Service) Delete(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := make([]Chain, 0, len(s.chains))
	for _, c := range s.chains {
		if c.ID != id {
			next = append(next, c)
		}
	}
	if len(next) == len(s.chains) {
		return ErrNotFound
	}
	if err := s.persist(next); err != nil {
		return err
	}
	s.chains = next
	return nil
}

func (s *Service) persist(list []Chain) error {
	raw, err := json.MarshalIndent(map[string]any{"chains": list}, "", "  ")
	if err != nil {
		return err
	}
	return config.WriteFileAtomic(s.file, raw)
}

// Run inicia a cadeia em segundo plano e devolve uma cópia do registro da execução.
func (s *Service) Run(id string) (store.ChainRun, error) {
	c, ok := s.Get(id) // Get já devolve cópia: a goroutine não compartilha Steps com o armazenamento
	if !ok {
		return store.ChainRun{}, ErrNotFound
	}
	s.mu.Lock()
	switch {
	case s.closed:
		s.mu.Unlock()
		return store.ChainRun{}, ErrClosed
	case s.running[id]:
		s.mu.Unlock()
		return store.ChainRun{}, ErrAlreadyRunning
	}
	s.running[id] = true
	s.wg.Add(1)
	s.mu.Unlock()

	started := s.now()
	run := store.ChainRun{
		ID:        newID("r"),
		ChainID:   c.ID,
		ChainName: c.Name,
		Status:    store.StatusRunning,
		StartedAt: started,
	}
	for _, b := range c.Steps {
		run.Steps = append(run.Steps, store.StepRun{BotID: b, Status: StepPending})
	}
	s.save(run)
	snapshot := run
	snapshot.Steps = append([]store.StepRun(nil), run.Steps...)
	go func() {
		defer s.wg.Done()
		defer func() {
			s.mu.Lock()
			delete(s.running, id)
			s.mu.Unlock()
		}()
		s.execute(c, run)
	}()
	return snapshot, nil
}

// execute roda os passos em ordem e espera cada um terminar. Um passo parado
// (pelo operador ou pelo encerramento) encerra a cadeia, mesmo sem StopOnError.
func (s *Service) execute(c Chain, run store.ChainRun) store.ChainRun {
	failed, stopped := false, false
	for i, botID := range c.Steps {
		if stopped || (failed && c.StopOnError) || s.isClosed() {
			if s.isClosed() {
				stopped = true
			}
			run.Steps[i].Status = StepSkipped
			continue
		}
		var out string
		if i+1 < len(c.Steps) {
			if next, err := handoff.For(s.handoffDir, c.Steps[i+1]); err == nil {
				out = next.Inbox
			}
		}
		run.Steps[i].Status = store.StatusRunning
		s.save(run)
		e, done, err := s.starter.Start(botID, runner.StartOptions{Trigger: "cadeia " + c.Name, ChainRunID: run.ID, OutputDir: out})
		run.Steps[i].ExecID = e.ID
		if err != nil {
			run.Steps[i].Status = store.StatusInfraError
			if run.Error == "" {
				run.Error = botID + ": " + err.Error()
			}
			failed = true
			stopped = errors.Is(err, runner.ErrShuttingDown)
			s.save(run)
			continue
		}
		<-done
		final, _ := s.st.Execution(e.ID)
		run.Steps[i].Status = final.Status
		run.Steps[i].DurationMs = final.DurationMs
		switch final.Status {
		case store.StatusSuccess:
		case store.StatusStopped:
			stopped = true
			if run.Error == "" {
				run.Error = botID + " foi parado"
			}
		default:
			failed = true
			if run.Error == "" {
				run.Error = botID + " terminou com " + final.Status
			}
		}
		s.save(run)
	}
	ended := s.now()
	run.EndedAt = &ended
	switch {
	case stopped:
		run.Status = store.StatusStopped
	case failed:
		run.Status = store.StatusFailed
	default:
		run.Status = store.StatusSuccess
	}
	s.save(run)
	return run
}

func (s *Service) save(run store.ChainRun) {
	cp := run
	cp.Steps = append([]store.StepRun(nil), run.Steps...)
	s.st.SaveChainRun(cp)
	s.pub.Publish("chain", cp)
}

const idRandomBytes = 5 // 10 caracteres hexadecimais

// newID gera um id curto e imprevisível: prefixo + hexadecimal aleatório.
func newID(prefix string) string {
	b := make([]byte, idRandomBytes)
	if _, err := rand.Read(b); err != nil {
		panic("chains: sem fonte de aleatoriedade: " + err.Error()) // crypto/rand só falha se o sistema está quebrado
	}
	return prefix + hex.EncodeToString(b)
}
