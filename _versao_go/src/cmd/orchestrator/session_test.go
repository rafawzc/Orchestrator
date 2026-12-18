package main

import (
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"testing"
)

func TestNewTokenIs32RandomBytesHex(t *testing.T) {
	a, err := newToken()
	if err != nil {
		t.Fatal(err)
	}
	b, _ := newToken()
	if !regexp.MustCompile(`^[0-9a-f]{64}$`).MatchString(a) || a == b {
		t.Fatalf("token inesperado: %q %q", a, b)
	}
}

func TestSessionFilesRoundTripAndCleanup(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	if err := writeSession(dir, "abc", 9123); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" {
		for _, n := range []string{tokenFile, portFile} {
			info, err := os.Stat(filepath.Join(dir, n))
			if err != nil || info.Mode().Perm() != 0o600 {
				t.Fatalf("%s: %v %v", n, info, err)
			}
		}
	}
	tok, port, err := readSession(dir)
	if err != nil || tok != "abc" || port != 9123 {
		t.Fatalf("readSession = %q %d %v", tok, port, err)
	}
	removeSession(dir, "outro") // não é a sessão deste processo: não apaga
	if _, _, err := readSession(dir); err != nil {
		t.Fatal("removeSession apagou a sessão de outro processo")
	}
	removeSession(dir, "abc")
	if _, _, err := readSession(dir); err == nil {
		t.Fatal("arquivos deveriam ter sido apagados")
	}
}

func TestReadSessionRejectsGarbage(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, tokenFile), []byte("abc"), 0o600)
	os.WriteFile(filepath.Join(dir, portFile), []byte("não é número"), 0o600)
	if _, _, err := readSession(dir); err == nil {
		t.Fatal("porta inválida deveria falhar")
	}
	os.WriteFile(filepath.Join(dir, portFile), []byte("99999"), 0o600)
	if _, _, err := readSession(dir); err == nil {
		t.Fatal("porta fora do intervalo deveria falhar")
	}
}
