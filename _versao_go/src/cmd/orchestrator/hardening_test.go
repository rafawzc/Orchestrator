package main

import (
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestLogFileRedactsPermissionsAndCreates(t *testing.T) {
	path := filepath.Join(t.TempDir(), "logs", "orchestrator.log")
	f, err := newRotatingFile(path, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.Write([]byte("falha ao enviar para ana@exemplo.com cpf 123.456.789-09\n")); err != nil {
		t.Fatal(err)
	}
	f.Close()
	raw, _ := os.ReadFile(path)
	if strings.Contains(string(raw), "ana@exemplo.com") || strings.Contains(string(raw), "123.456.789-09") {
		t.Fatalf("dado pessoal no log: %q", raw)
	}
	if !strings.Contains(string(raw), "falha ao enviar") || !strings.HasSuffix(string(raw), "\n") {
		t.Fatalf("log deveria manter o texto e a quebra de linha: %q", raw)
	}
	if runtime.GOOS != "windows" {
		fi, _ := os.Stat(path)
		di, _ := os.Stat(filepath.Dir(path))
		if fi.Mode().Perm() != 0o600 || di.Mode().Perm() != 0o700 {
			t.Fatalf("permissões: %v %v", fi.Mode().Perm(), di.Mode().Perm())
		}
	}
}

func TestLogFileRetention24h(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "orchestrator.log")
	old := time.Now().Add(-30 * time.Hour)
	os.WriteFile(path, []byte("velho\n"), 0o600)
	os.WriteFile(path+".1", []byte("antigo\n"), 0o600)
	os.Chtimes(path, old, old)
	os.Chtimes(path+".1", old, old)
	f, err := newRotatingFile(path, maxLogBytes)
	if err != nil {
		t.Fatal(err)
	}
	f.Write([]byte("novo\n"))
	f.Close()
	if _, err := os.Stat(path + ".1"); err == nil {
		t.Error(".1 com mais de 24h deveria ser apagado")
	}
	raw, _ := os.ReadFile(path)
	if string(raw) != "novo\n" {
		t.Fatalf("log atual com mais de 24h deveria ser truncado: %q", raw)
	}
}

func TestLogFileKeepsRecentContent(t *testing.T) {
	path := filepath.Join(t.TempDir(), "orchestrator.log")
	os.WriteFile(path, []byte("recente\n"), 0o600)
	f, _ := newRotatingFile(path, maxLogBytes)
	f.Write([]byte("novo\n"))
	f.Close()
	raw, _ := os.ReadFile(path)
	if string(raw) != "recente\nnovo\n" {
		t.Fatalf("%q", raw)
	}
}

func TestAlreadyRunningRequiresOurSystemJSON(t *testing.T) {
	probe := func(body string) bool {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			w.Write([]byte(body))
		}))
		defer srv.Close()
		_, p, _ := net.SplitHostPort(srv.Listener.Addr().String())
		port, _ := strconv.Atoi(p)
		return alreadyRunning(port, "tok")
	}
	if !probe(`{"version":"2.0","started_at":"2026-01-01T00:00:00Z"}`) {
		t.Error("resposta válida deveria confirmar")
	}
	for _, b := range []string{`ok`, `{}`, `{"version":"2"}`, `{"started_at":"x"}`, `[]`} {
		if probe(b) {
			t.Errorf("%q não deveria confirmar", b)
		}
	}
}

func TestRemoveWindowProfile(t *testing.T) {
	root := t.TempDir()
	prof := filepath.Join(root, "data", "janela", "Default")
	os.MkdirAll(prof, 0o755)
	os.WriteFile(filepath.Join(prof, "Cookies"), []byte("x"), 0o600)
	removeWindowProfile(root)
	if _, err := os.Stat(filepath.Join(root, "data", "janela")); err == nil {
		t.Fatal("perfil deveria ser apagado")
	}
	removeWindowProfile(root) // sem pasta: não falha
}
