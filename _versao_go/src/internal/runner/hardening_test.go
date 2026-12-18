package runner

import (
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"orchestrator/internal/bots"
	"orchestrator/internal/store"
)

type capturePub struct {
	mu     sync.Mutex
	events []any
}

func (p *capturePub) Publish(kind string, data any) {
	if kind != "execution" {
		return
	}
	p.mu.Lock()
	p.events = append(p.events, data)
	p.mu.Unlock()
}

func TestPublishedExecutionHasMaskedNote(t *testing.T) {
	m, st := setup(t, "echo 'ORCH_DONE success enviado para 123.456.789-09'\nsleep 30\n", nil)
	pub := &capturePub{}
	m.pub = pub
	runAndWait(t, m, st)
	pub.mu.Lock()
	defer pub.mu.Unlock()
	found := false
	for _, ev := range pub.events {
		e := ev.(store.Execution)
		if strings.Contains(e.Note, "123.456.789-09") {
			t.Fatalf("CPF vazou no evento publicado: %q", e.Note)
		}
		if e.Note != "" {
			found = true
		}
	}
	if !found {
		t.Fatal("nenhum evento com nota")
	}
}

func TestCommandRelativePathStaysInsideBotFolder(t *testing.T) {
	m, _ := setup(t, "", nil)
	dir := filepath.Join(t.TempDir(), "bot")
	for _, cmd := range []string{"../fora.sh", "sub/../../fora.sh", ".." + string(filepath.Separator) + "x"} {
		if _, err := m.command(bots.Bot{Path: dir, Command: []string{cmd}}); err == nil {
			t.Errorf("%q deveria ser recusado", cmd)
		}
	}
	argv, err := m.command(bots.Bot{Path: dir, Command: []string{"sub/run.sh", "x"}})
	if err != nil || argv[0] != filepath.Join(dir, "sub/run.sh") || argv[1] != "x" {
		t.Fatalf("relativo dentro da pasta: %v %v", argv, err)
	}
	argv, err = m.command(bots.Bot{Path: dir, Command: []string{"sh", "x"}})
	if err != nil || argv[0] != "sh" {
		t.Fatalf("nome simples fica para o PATH: %v %v", argv, err)
	}
}

func TestBatRejectsCmdMetacharacters(t *testing.T) {
	m, _ := setup(t, "", nil)
	dir := t.TempDir()
	for _, c := range []string{"&", "|", "<", ">", "^", "%", "!"} {
		entry := filepath.Join(dir, "a"+c+"b.bat")
		writeFile(t, entry)
		_, err := m.command(bots.Bot{Path: dir, Type: "bat", Entry: entry})
		if err == nil || !strings.Contains(err.Error(), "caracteres") {
			t.Errorf("%q deveria ser recusado com erro claro: %v", c, err)
		}
	}
	ok := filepath.Join(dir, "ok.bat")
	writeFile(t, ok)
	if _, err := m.command(bots.Bot{Path: dir, Type: "bat", Entry: ok}); err != nil {
		t.Fatal(err)
	}
}

func writeFile(t *testing.T, p string) {
	t.Helper()
	if err := os.WriteFile(p, []byte("@echo off\n"), 0o644); err != nil {
		t.Fatal(err)
	}
}
