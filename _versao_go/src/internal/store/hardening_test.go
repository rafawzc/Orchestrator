package store

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

func newClock() *clock { return &clock{time.Date(2026, 12, 18, 10, 0, 0, 0, time.Local)} }

func TestExecutionNoteAndAlertTitleRedacted(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	e := s.StartExecution(Execution{BotID: "a", Note: "falhou para ana@x.com"})
	if strings.Contains(e.Note, "ana@x.com") {
		t.Errorf("Start vazou: %q", e.Note)
	}
	u, _ := s.UpdateExecution(e.ID, func(e Execution) Execution { e.Note = "cpf 123.456.789-09 " + strings.Repeat("n", 900); return e })
	if strings.Contains(u.Note, "123.456") || len([]rune(u.Note)) > 520 {
		t.Errorf("Update vazou/não truncou: %q", u.Note)
	}
	got, _ := s.Execution(e.ID)
	if got.Note != u.Note {
		t.Errorf("valor guardado difere do devolvido")
	}
	e.Status, e.Note = StatusFailed, "joao@y.com"
	s.FinishExecution(e)
	if got, _ := s.Execution(e.ID); got.Note != "[email]" {
		t.Errorf("Finish vazou: %q", got.Note)
	}
	a := s.RaiseAlert(Alert{Title: "erro com joao@x.com", Detail: "d"})
	if strings.Contains(a.Title, "joao@x.com") {
		t.Errorf("título vazou: %q", a.Title)
	}
}

func TestBotStateMasksRecursivelyAndValidates(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	err := s.SetBotState("a", "k", json.RawMessage(`{"email":"ana@x.com","list":["cpf 123.456.789-09",1,true,null],"n":{"deep":"tel (11) 91234-5678"}}`))
	if err != nil {
		t.Fatal(err)
	}
	raw := string(s.BotState("a")["k"])
	for _, bad := range []string{"ana@x.com", "123.456", "91234"} {
		if strings.Contains(raw, bad) {
			t.Errorf("estado vazou %q: %s", bad, raw)
		}
	}
	if !strings.Contains(raw, "[email]") || !strings.Contains(raw, `1,true,null`) {
		t.Errorf("estrutura perdida: %s", raw)
	}
	if err := s.SetBotState("a", "bad", json.RawMessage(`{nao json`)); err == nil {
		t.Error("JSON inválido deveria ser recusado")
	}
	if _, ok := s.BotState("a")["bad"]; ok {
		t.Error("JSON inválido não pode ser guardado")
	}
	big := json.RawMessage(`"` + strings.Repeat("x", 5000) + `"`)
	if err := s.SetBotState("a", "big", big); err == nil {
		t.Error("valor acima de 4 KB deveria ser recusado")
	}
}

func TestBotStateKeyLimit(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	for i := 0; i < 50; i++ {
		if err := s.SetBotState("a", fmt.Sprintf("k%d", i), json.RawMessage(`1`)); err != nil {
			t.Fatalf("chave %d: %v", i, err)
		}
	}
	if err := s.SetBotState("a", "extra", json.RawMessage(`1`)); err == nil {
		t.Error("51ª chave deveria ser recusada")
	}
	if err := s.SetBotState("a", "k3", json.RawMessage(`2`)); err != nil {
		t.Errorf("atualizar chave existente deve funcionar: %v", err)
	}
	if err := s.SetBotState("b", "x", json.RawMessage(`1`)); err != nil {
		t.Errorf("limite é por bot: %v", err)
	}
}

func TestBotStateExpiresAndPersists(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	s.SetBotState("a", "velha", json.RawMessage(`"x"`))
	c.t = c.t.Add(20 * time.Hour)
	s.SetBotState("a", "nova", json.RawMessage(`"y"`))
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s = open(t, dir, c)
	if len(s.BotState("a")) != 2 {
		t.Fatalf("estado deveria persistir: %v", s.BotState("a"))
	}
	c.t = c.t.Add(10 * time.Hour)
	s.Prune()
	st := s.BotState("a")
	if _, ok := st["velha"]; ok || len(st) != 1 {
		t.Fatalf("só a chave velha deveria expirar: %v", st)
	}
}

func TestPrivatePermissions(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("permissões POSIX")
	}
	dir := filepath.Join(t.TempDir(), "data")
	s := open(t, dir, newClock())
	s.AddLogs([]LogEntry{{BotID: "a", Msg: "x"}})
	s.FinishExecution(s.StartExecution(Execution{BotID: "a"}))
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]os.FileMode{
		dir: 0o700, filepath.Join(dir, "logs"): 0o700,
		filepath.Join(dir, "executions.json"): 0o600, filepath.Join(dir, "stats.json"): 0o600,
	} {
		if fi, err := os.Stat(path); err != nil || fi.Mode().Perm() != want {
			t.Errorf("%s: %v %v, quer %v", path, fi, err, want)
		}
	}
	files, _ := filepath.Glob(filepath.Join(dir, "logs", "*.jsonl"))
	if len(files) != 1 {
		t.Fatalf("esperava 1 jsonl: %v", files)
	}
	if fi, _ := os.Stat(files[0]); fi.Mode().Perm() != 0o600 {
		t.Errorf("jsonl %v", fi.Mode().Perm())
	}
}

func TestLogFileRotatesPerHour(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	s.AddLogs([]LogEntry{{BotID: "a", Msg: "um"}})
	c.t = c.t.Add(time.Hour)
	s.AddLogs([]LogEntry{{BotID: "a", Msg: "dois"}})
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	files, _ := filepath.Glob(filepath.Join(dir, "logs", "*.jsonl"))
	if len(files) != 2 {
		t.Fatalf("esperava 2 arquivos (um por hora): %v", files)
	}
}

func TestLogsTrimmedInBlocks(t *testing.T) {
	s, err := Open(Options{Dir: t.TempDir(), DetailTTL: 24 * time.Hour, StatsDays: 7, Now: newClock().now, MaxLogs: 100})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for i := 0; i < 105; i++ {
		s.AddLogs([]LogEntry{{Msg: "x"}})
	}
	if n := len(s.logs); n != 105 {
		t.Errorf("não deveria cortar antes de 110%%: %d", n)
	}
	for i := 0; i < 6; i++ {
		s.AddLogs([]LogEntry{{Msg: "x"}})
	}
	if n := len(s.logs); n != 100 {
		t.Errorf("ao passar de 110%% deveria cortar para 100, ficou %d", n)
	}
	if got := s.Logs(LogQuery{Limit: 1}); got[0].ID != 111 {
		t.Errorf("deveria manter os mais novos: %+v", got)
	}
}

func TestSequentialPersistedIDs(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	s := open(t, dir, c)
	l := s.AddLogs([]LogEntry{{Msg: "a"}, {Msg: "b"}})
	e := s.StartExecution(Execution{BotID: "a"})
	if l[0].ID != 1 || l[1].ID != 2 || e.ID != 1 {
		t.Fatalf("logs 1,2 e execução 1: %d %d %d", l[0].ID, l[1].ID, e.ID)
	}
	s.Close()
	s = open(t, dir, c)
	if got := s.AddLogs([]LogEntry{{Msg: "c"}})[0].ID; got != 3 {
		t.Fatalf("ID de log após reabrir deveria ser 3, veio %d", got)
	}
	if got := s.StartExecution(Execution{BotID: "a"}).ID; got != 2 {
		t.Fatalf("ID de execução após reabrir deveria ser 2, veio %d", got)
	}
	s.Close()
	// sem meta.json: continua acima do maior ID existente
	os.Remove(filepath.Join(dir, "meta.json"))
	s = open(t, dir, c)
	defer s.Close()
	if got := s.AddLogs([]LogEntry{{Msg: "d"}})[0].ID; got != 4 {
		t.Fatalf("sem meta.json deveria seguir de 4, veio %d", got)
	}
}

func TestCorruptJSONIsKeptThenPruned(t *testing.T) {
	dir, c := t.TempDir(), newClock()
	os.MkdirAll(dir, 0o700)
	os.WriteFile(filepath.Join(dir, "alerts.json"), []byte(`[{"id":1,"title":"ok"},{"id":`), 0o600)
	os.WriteFile(filepath.Join(dir, "stats.json"), []byte(`{"2026-12-18":{"a":{"runs":"x"}}}`), 0o600)
	var mu sync.Mutex
	var msgs []string
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: c.now,
		Logf: func(f string, a ...any) { mu.Lock(); msgs = append(msgs, fmt.Sprintf(f, a...)); mu.Unlock() }})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if len(s.Alerts()) != 0 || len(s.Stats()) != 0 {
		t.Fatalf("corrompidos não podem ser parcialmente carregados: %v %v", s.Alerts(), s.Stats())
	}
	mu.Lock()
	if len(msgs) != 2 {
		t.Errorf("esperava 2 erros registrados: %v", msgs)
	}
	mu.Unlock()
	if _, err := os.Stat(filepath.Join(dir, "alerts.json.corrompido")); err != nil {
		t.Fatal("cópia corrompida deveria existir")
	}
	c.t = c.t.Add(25 * time.Hour)
	s.Prune()
	if left, _ := filepath.Glob(filepath.Join(dir, "*.corrompido")); len(left) != 0 {
		t.Errorf("corrompidos deveriam ser apagados após o TTL: %v", left)
	}
}

func TestPersistErrorReported(t *testing.T) {
	dir := t.TempDir()
	var logged int
	var mu sync.Mutex
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: newClock().now,
		Logf: func(string, ...any) { mu.Lock(); logged++; mu.Unlock() }})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if s.PersistError() != "" {
		t.Fatalf("sem erro esperado: %s", s.PersistError())
	}
	blocker := filepath.Join(dir, "stats.json")
	os.Remove(blocker)
	os.MkdirAll(filepath.Join(blocker, "x"), 0o700)
	s.FinishExecution(s.StartExecution(Execution{BotID: "a", Status: StatusSuccess}))
	s.flush()
	if s.PersistError() == "" {
		t.Fatal("erro de gravação deveria ser exposto")
	}
	mu.Lock()
	if logged == 0 {
		t.Error("erro deveria passar pelo Logf")
	}
	mu.Unlock()
	os.RemoveAll(blocker)
	s.FinishExecution(s.StartExecution(Execution{BotID: "a", Status: StatusSuccess}))
	s.flush()
	if s.PersistError() != "" {
		t.Errorf("erro deveria limpar após sucesso: %s", s.PersistError())
	}
}

func TestWritesAreDeferredAndCloseFlushes(t *testing.T) {
	dir := t.TempDir()
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: newClock().now, Debounce: time.Hour})
	if err != nil {
		t.Fatal(err)
	}
	s.RaiseAlert(Alert{Title: "t"})
	raw, _ := os.ReadFile(filepath.Join(dir, "alerts.json"))
	if strings.Contains(string(raw), `"t"`) {
		t.Fatal("escrita deveria ser adiada")
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	raw, _ = os.ReadFile(filepath.Join(dir, "alerts.json"))
	if !strings.Contains(string(raw), `"t"`) {
		t.Fatal("Close deveria gravar")
	}
	if err := s.Close(); err != nil {
		t.Fatalf("Close duas vezes deve ser inofensivo: %v", err)
	}
}
