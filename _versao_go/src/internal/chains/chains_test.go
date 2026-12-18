package chains

import (
	"errors"
	"regexp"
	"strings"
	"testing"
	"time"

	"orchestrator/internal/config"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
)

type nopPub struct{}

func (nopPub) Publish(string, any) {}

// fakeStarter finge rodar bots: o status final vem de results.
type fakeStarter struct {
	st      *store.Store
	results map[string]string
	outputs map[string]string
	hook    func(botID string) // chamado dentro de Start
	block   chan struct{}      // se não nulo, o bot só termina quando fechado
}

func (f *fakeStarter) Start(botID string, opt runner.StartOptions) (store.Execution, <-chan struct{}, error) {
	if f.results[botID] == "missing" {
		return store.Execution{}, nil, errors.New("bot não encontrado")
	}
	f.outputs[botID] = opt.OutputDir
	if f.hook != nil {
		f.hook(botID)
	}
	e := f.st.StartExecution(store.Execution{BotID: botID, ChainRunID: opt.ChainRunID})
	done := make(chan struct{})
	go func() {
		time.Sleep(20 * time.Millisecond) // o status só é gravado depois: testa a corrida antiga
		if f.block != nil {
			<-f.block
		}
		e.Status = f.results[botID]
		f.st.FinishExecution(e)
		close(done)
	}()
	return e, done, nil
}

func newService(t *testing.T, results map[string]string, opts ...Option) (*Service, *fakeStarter) {
	t.Helper()
	cfg, _ := config.Load(t.TempDir())
	st, err := store.Open(store.Options{Dir: cfg.DataDir, DetailTTL: time.Hour, StatsDays: 7})
	if err != nil {
		t.Fatal(err)
	}
	fs := &fakeStarter{st: st, results: results, outputs: map[string]string{}}
	s, err := New(cfg, st, fs, nopPub{}, opts...)
	if err != nil {
		t.Fatal(err)
	}
	return s, fs
}

func TestChainSuccessPassesOutboxToNextInbox(t *testing.T) {
	s, fs := newService(t, map[string]string{"a": store.StatusSuccess, "b": store.StatusSuccess})
	c, err := s.Save(Chain{Name: "AB", Steps: []string{"a", "b"}, StopOnError: true})
	if err != nil {
		t.Fatal(err)
	}
	run := s.execute(c, store.ChainRun{ID: "r1", Steps: []store.StepRun{{BotID: "a", Status: StepPending}, {BotID: "b", Status: StepPending}}})
	if run.Status != store.StatusSuccess || run.Steps[1].Status != store.StatusSuccess {
		t.Fatalf("cadeia deveria terminar com sucesso: %+v", run)
	}
	if fs.outputs["a"] == "" || fs.outputs["b"] != "" {
		t.Fatalf("saída de a deveria ir para a inbox de b: %+v", fs.outputs)
	}
}

func TestChainStopsOnError(t *testing.T) {
	s, _ := newService(t, map[string]string{"a": store.StatusFailed, "b": store.StatusSuccess})
	c, _ := s.Save(Chain{Name: "AB", Steps: []string{"a", "b"}, StopOnError: true})
	run := s.execute(c, store.ChainRun{ID: "r1", Steps: []store.StepRun{{BotID: "a", Status: StepPending}, {BotID: "b", Status: StepPending}}})
	if run.Status != store.StatusFailed || run.Steps[1].Status != StepSkipped {
		t.Fatalf("b deveria ser pulado: %+v", run)
	}
}

func TestSaveValidatesAndPersists(t *testing.T) {
	s, _ := newService(t, nil)
	if _, err := s.Save(Chain{Name: " ", Steps: []string{"a"}}); err == nil {
		t.Error("nome vazio deveria falhar")
	}
	if _, err := s.Save(Chain{Name: "x"}); err == nil {
		t.Error("cadeia sem passos deveria falhar")
	}
	c, _ := s.Save(Chain{Name: "x", Steps: []string{"a"}})
	c.Name = "y"
	if _, err := s.Save(c); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.Get(c.ID); got.Name != "y" {
		t.Fatal("atualização não aplicada")
	}
	if err := s.Delete(c.ID); err != nil || len(s.List()) != 0 {
		t.Fatal("exclusão falhou")
	}
}

func TestStoppedStepEndsChainEvenWithoutStopOnError(t *testing.T) {
	s, _ := newService(t, map[string]string{"a": store.StatusStopped, "b": store.StatusSuccess})
	c, _ := s.Save(Chain{Name: "AB", Steps: []string{"a", "b"}, StopOnError: false})
	run := s.execute(c, store.ChainRun{ID: "r1", Steps: []store.StepRun{{BotID: "a"}, {BotID: "b"}}})
	if run.Status != store.StatusStopped || run.Steps[1].Status != StepSkipped {
		t.Fatalf("parada deveria encerrar a cadeia: %+v", run)
	}
}

func TestFailureWithoutStopOnErrorContinues(t *testing.T) {
	s, _ := newService(t, map[string]string{"a": store.StatusFailed, "b": store.StatusSuccess})
	c, _ := s.Save(Chain{Name: "AB", Steps: []string{"a", "b"}})
	run := s.execute(c, store.ChainRun{ID: "r1", Steps: []store.StepRun{{BotID: "a"}, {BotID: "b"}}})
	if run.Status != store.StatusFailed || run.Steps[1].Status != store.StatusSuccess {
		t.Fatalf("b deveria rodar: %+v", run)
	}
}

func TestCloseBlocksNewRunsAndSteps(t *testing.T) {
	s, fs := newService(t, map[string]string{"a": store.StatusSuccess, "b": store.StatusSuccess})
	c, _ := s.Save(Chain{Name: "AB", Steps: []string{"a", "b"}})
	fs.hook = func(id string) {
		if id == "a" {
			s.Close()
		}
	}
	run := s.execute(c, store.ChainRun{ID: "r1", Steps: []store.StepRun{{BotID: "a"}, {BotID: "b"}}})
	if run.Steps[1].Status != StepSkipped || run.Status != store.StatusStopped {
		t.Fatalf("depois do Close nenhum passo novo pode iniciar: %+v", run)
	}
	if _, err := s.Run(c.ID); !errors.Is(err, ErrClosed) {
		t.Fatalf("Run após Close = %v", err)
	}
}

func TestRunErrorsAndIsolation(t *testing.T) {
	block := make(chan struct{})
	s, fs := newService(t, map[string]string{"a": store.StatusSuccess})
	fs.block = block
	if _, err := s.Run("nada"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("esperava ErrNotFound: %v", err)
	}
	c, _ := s.Save(Chain{Name: "A", Steps: []string{"a"}})
	run, err := s.Run(c.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Run(c.ID); !errors.Is(err, ErrAlreadyRunning) {
		t.Fatalf("esperava ErrAlreadyRunning: %v", err)
	}
	run.Steps[0].Status = "adulterado" // o retorno é uma cópia: não pode afetar a goroutine
	close(block)
	if !s.Wait(5 * time.Second) {
		t.Fatal("cadeia não terminou")
	}
	runs := s.st.ChainRuns(c.ID, 5)
	if len(runs) != 1 || runs[0].Status != store.StatusSuccess || runs[0].Steps[0].Status != store.StatusSuccess {
		t.Fatalf("registro final inesperado: %+v", runs)
	}
}

func TestGetReturnsCopyOfSteps(t *testing.T) {
	s, _ := newService(t, nil)
	c, _ := s.Save(Chain{Name: "A", Steps: []string{"a"}})
	got, _ := s.Get(c.ID)
	got.Steps[0] = "x"
	if again, _ := s.Get(c.ID); again.Steps[0] != "a" {
		t.Fatal("Steps compartilhados com o armazenamento")
	}
	c.Steps[0] = "y"
	if again, _ := s.Get(c.ID); again.Steps[0] != "a" {
		t.Fatal("Save guardou o slice do chamador")
	}
}

func TestDuplicateNameRejected(t *testing.T) {
	s, _ := newService(t, nil)
	first, err := s.Save(Chain{Name: "Fechamento", Steps: []string{"a"}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Save(Chain{Name: "  fechamento ", Steps: []string{"a"}}); !errors.Is(err, ErrDuplicateName) {
		t.Fatalf("esperava ErrDuplicateName: %v", err)
	}
	first.StopOnError = true
	if _, err := s.Save(first); err != nil {
		t.Fatalf("atualizar a si mesma com o mesmo nome deve valer: %v", err)
	}
}

func TestDomainValidation(t *testing.T) {
	s, _ := newService(t, nil, WithExists(func(id string) bool { return id != "zzz" }))
	cases := map[string]Chain{
		"passo inexistente": {Name: "x", Steps: []string{"a", "zzz"}},
		"nome longo":        {Name: strings.Repeat("n", MaxNameLen+1), Steps: []string{"a"}},
		"passos demais":     {Name: "x", Steps: make([]string, MaxSteps+1)},
		"sem passos":        {Name: "x"},
		"sem nome":          {Steps: []string{"a"}},
	}
	for name, c := range cases {
		var inv *InvalidError
		if _, err := s.Save(c); !errors.As(err, &inv) {
			t.Errorf("%s: esperava InvalidError, veio %v", name, err)
		}
	}
}

func TestInjectedClock(t *testing.T) {
	fixed := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	s, _ := newService(t, map[string]string{"a": store.StatusSuccess}, WithClock(func() time.Time { return fixed }))
	c, _ := s.Save(Chain{Name: "A", Steps: []string{"a"}})
	run, err := s.Run(c.ID)
	if err != nil {
		t.Fatal(err)
	}
	if !run.StartedAt.Equal(fixed) {
		t.Fatalf("StartedAt = %v", run.StartedAt)
	}
	s.Wait(5 * time.Second)
	if runs := s.st.ChainRuns(c.ID, 1); len(runs) != 1 || runs[0].EndedAt == nil || !runs[0].EndedAt.Equal(fixed) {
		t.Fatalf("EndedAt deveria usar o relógio injetado: %+v", runs)
	}
}

func TestIDsAreRandomHex(t *testing.T) {
	re := regexp.MustCompile(`^[cr][0-9a-f]{10}$`)
	seen := map[string]bool{}
	for i := 0; i < 200; i++ {
		for _, p := range []string{"c", "r"} {
			id := newID(p)
			if !re.MatchString(id) || (id[0] != p[0]) || seen[id] {
				t.Fatalf("id inválido ou repetido: %q", id)
			}
			seen[id] = true
		}
	}
	s, _ := newService(t, nil)
	c, err := s.Save(Chain{Name: "x", Steps: []string{"a"}})
	if err != nil || !regexp.MustCompile(`^c[0-9a-f]{10}$`).MatchString(c.ID) {
		t.Fatalf("id da cadeia: %q %v", c.ID, err)
	}
}
