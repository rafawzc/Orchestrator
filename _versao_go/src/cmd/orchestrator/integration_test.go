package main

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func goBinary() string {
	if p, err := exec.LookPath("go"); err == nil {
		return p
	}
	return filepath.Join(runtime.GOROOT(), "bin", "go")
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port
}

func buildBinary(t *testing.T) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "orchestrator-test")
	if runtime.GOOS == "windows" {
		bin += ".exe"
	}
	out, err := exec.Command(goBinary(), "build", "-o", bin, ".").CombinedOutput()
	if err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	return bin
}

func call(t *testing.T, method, url, token string, client *http.Client) *http.Response {
	t.Helper()
	req, _ := http.NewRequest(method, url, nil)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	req.Header.Set("X-Orch", "1")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	return resp
}

func TestBinaryLifecycle(t *testing.T) {
	if testing.Short() {
		t.Skip("compila o binário")
	}
	bin := buildBinary(t)
	root := t.TempDir()
	port := freePort(t)
	base := fmt.Sprintf("http://127.0.0.1:%d", port)
	args := []string{"-root", root, "-no-window", "-port", fmt.Sprint(port)}
	client := &http.Client{Timeout: 3 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	first := exec.CommandContext(ctx, bin, args...)
	if err := first.Start(); err != nil {
		t.Fatal(err)
	}
	exited := make(chan error, 1)
	go func() { exited <- first.Wait() }()

	dataDir := filepath.Join(root, "data")
	var token string
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		if tok, p, err := readSession(dataDir); err == nil && p == port {
			if resp, err := client.Get(base + "/"); err == nil {
				resp.Body.Close()
				token = tok
				break
			}
		}
		time.Sleep(100 * time.Millisecond)
	}
	if token == "" {
		t.Fatal("o orquestrador não subiu")
	}

	if resp := call(t, "GET", base+"/api/system", "", client); resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("sem token = %d", resp.StatusCode)
	}
	if resp := call(t, "GET", base+"/api/system", token, client); resp.StatusCode != http.StatusOK {
		t.Fatalf("com token = %d", resp.StatusCode)
	}
	resp := call(t, "GET", base+"/login?t="+token, "", client)
	if resp.StatusCode != http.StatusSeeOther || !strings.Contains(resp.Header.Get("Set-Cookie"), "orch_session=") {
		t.Fatalf("login = %d %q", resp.StatusCode, resp.Header.Get("Set-Cookie"))
	}
	if logBytes, _ := os.ReadFile(filepath.Join(root, "logs", "orchestrator.log")); strings.Contains(string(logBytes), token) {
		t.Fatal("o token vazou para o log")
	}

	// segunda instância: detecta a primeira, não abre nada e sai com 0
	second := exec.Command(bin, args...)
	done := make(chan error, 1)
	go func() { done <- second.Run() }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("segunda instância deveria sair com 0: %v", err)
		}
	case <-time.After(15 * time.Second):
		second.Process.Kill()
		t.Fatal("segunda instância não saiu")
	}

	if resp := call(t, "POST", base+"/api/shutdown", token, client); resp.StatusCode != http.StatusAccepted {
		t.Fatalf("shutdown = %d", resp.StatusCode)
	}
	select {
	case err := <-exited:
		if err != nil {
			t.Fatalf("primeira instância saiu com erro: %v", err)
		}
	case <-time.After(20 * time.Second):
		t.Fatal("a primeira instância não encerrou")
	}
	if _, _, err := readSession(dataDir); err == nil {
		t.Fatal("session.token/session.port deveriam ser apagados no encerramento")
	}
}
