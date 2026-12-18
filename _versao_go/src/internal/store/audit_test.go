package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestBotStateNumbersAndSensitiveKeys(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	raw := json.RawMessage(`{"cpf":"123","Token":{"a":1},"API_KEY":[1],"ok":"x","big":12345678901,"n":42,"cartao_final":9}`)
	if err := s.SetBotState("a", "k", raw); err != nil {
		t.Fatal(err)
	}
	var got map[string]any
	if err := json.Unmarshal(s.BotState("a")["k"], &got); err != nil {
		t.Fatal(err)
	}
	for _, k := range []string{"cpf", "Token", "API_KEY", "cartao_final"} {
		if got[k] != "[segredo]" {
			t.Errorf("%s deveria virar [segredo]: %v", k, got[k])
		}
	}
	if got["big"] != "[cpf]" {
		t.Errorf("número longo deveria virar string mascarada: %v", got["big"])
	}
	if got["n"] != float64(42) || got["ok"] != "x" {
		t.Errorf("valores comuns devem ficar: %v", got)
	}
}

func TestExecutionsLimitCapsAt1000(t *testing.T) {
	s := open(t, t.TempDir(), newClock())
	for i := 0; i < 1100; i++ {
		s.StartExecution(Execution{BotID: "a"})
	}
	if got := len(s.Executions("", 5000)); got != 1000 {
		t.Errorf("limite deveria cair para 1000, veio %d", got)
	}
	if got := len(s.Executions("", 0)); got != 200 {
		t.Errorf("padrão deveria ser 200, veio %d", got)
	}
}

func TestMetaMigrationFromSingleNextID(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "meta.json"), []byte(`{"next_id":50}`), 0o600)
	s := open(t, dir, newClock())
	defer s.Close()
	if got := s.AddLogs([]LogEntry{{Msg: "a"}})[0].ID; got != 50 {
		t.Errorf("log deveria seguir de 50, veio %d", got)
	}
	if got := s.StartExecution(Execution{}).ID; got != 50 {
		t.Errorf("execução deveria seguir de 50, veio %d", got)
	}
}

func TestFailedWriteRequeuesLogsAndDirty(t *testing.T) {
	dir := t.TempDir()
	var mu sync.Mutex
	var msgs []string
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: newClock().now, Debounce: time.Hour,
		Logf: func(f string, a ...any) { mu.Lock(); msgs = append(msgs, fmt.Sprintf(f, a...)); mu.Unlock() }})
	if err != nil {
		t.Fatal(err)
	}
	fail := true
	s.writeFile = func(path string, raw []byte) error {
		if fail {
			return errors.New("disco cheio")
		}
		return os.WriteFile(path, raw, 0o600)
	}
	// logs/ vira arquivo: abrir o log da hora falha.
	os.RemoveAll(filepath.Join(dir, "logs"))
	os.WriteFile(filepath.Join(dir, "logs"), nil, 0o600)
	s.AddLogs([]LogEntry{{Msg: "um"}, {Msg: "dois"}})
	s.RaiseAlert(Alert{Title: "t"})
	if err := s.flush(); err == nil {
		t.Fatal("flush deveria falhar")
	}
	if s.PersistError() == "" {
		t.Fatal("falha deveria ser exposta")
	}
	fail = false
	os.Remove(filepath.Join(dir, "logs"))
	if err := s.flush(); err != nil {
		t.Fatalf("segundo flush deveria funcionar: %v", err)
	}
	raw, _ := os.ReadFile(filepath.Join(dir, "alerts.json"))
	if !strings.Contains(string(raw), `"t"`) {
		t.Error("alerts.json deveria ser regravado após a falha")
	}
	files, _ := filepath.Glob(filepath.Join(dir, "logs", "*.jsonl"))
	if len(files) != 1 {
		t.Fatalf("esperava 1 arquivo de log: %v", files)
	}
	body, _ := os.ReadFile(files[0])
	if strings.Count(string(body), "\n") != 2 || strings.Index(string(body), "um") > strings.Index(string(body), "dois") {
		t.Errorf("logs deveriam ser regravados em ordem, sem duplicar: %q", body)
	}
	if s.PersistError() != "" {
		t.Errorf("erro deveria limpar: %s", s.PersistError())
	}
	s.Close()
}

func TestPendingCapDropsExcessAndCloseReportsOnce(t *testing.T) {
	dir := t.TempDir()
	var mu sync.Mutex
	var msgs []string
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: newClock().now, Debounce: time.Hour,
		Logf: func(f string, a ...any) { mu.Lock(); msgs = append(msgs, fmt.Sprintf(f, a...)); mu.Unlock() }})
	if err != nil {
		t.Fatal(err)
	}
	os.RemoveAll(filepath.Join(dir, "logs"))
	os.WriteFile(filepath.Join(dir, "logs"), nil, 0o600)
	items := make([]LogEntry, maxPendingLogs+500)
	for i := range items {
		items[i] = LogEntry{Msg: "x"}
	}
	s.AddLogs(items)
	_ = s.flush()
	s.mu.RLock()
	n := len(s.pending)
	s.mu.RUnlock()
	if n != maxPendingLogs {
		t.Errorf("pending deveria ter teto %d, veio %d", maxPendingLogs, n)
	}
	if !strings.Contains(s.PersistError(), "500") {
		t.Errorf("descartes deveriam contar no PersistError: %q", s.PersistError())
	}
	mu.Lock()
	msgs = nil
	mu.Unlock()
	s.Close()
	s.Close()
	mu.Lock()
	defer mu.Unlock()
	count := 0
	for _, m := range msgs {
		if strings.Contains(m, "descartad") {
			count++
		}
	}
	if count != 1 {
		t.Errorf("Close deveria registrar descartes uma vez, registrou %d: %v", count, msgs)
	}
}
