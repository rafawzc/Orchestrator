package main

import (
	"bytes"
	"os"
	"path/filepath"
	"sync"
	"time"

	"orchestrator/internal/redact"
)

const (
	maxLogBytes = 5 << 20

	// Retenção do log do orquestrador: nada fica guardado por mais de 24 h.
	// O arquivo atual gira a cada 12 h e a cópia anterior (.1) é apagada depois de 12 h;
	// no início, um log atual parado há mais de 24 h é descartado.
	logMaxAge      = 24 * time.Hour
	logRotateAfter = logMaxAge / 2

	logFileMode = 0o600
	logDirMode  = 0o700
)

// rotatingFile grava o log do orquestrador com dados pessoais mascarados (redact.Text
// em cada linha), permissões restritas e retenção de 24 h. Passando de 5 MB, guarda só
// uma cópia anterior (.1), para o log nunca crescer sem limite.
type rotatingFile struct {
	mu   sync.Mutex
	path string
	max  int64
	now  func() time.Time
	f    *os.File
	size int64
	born time.Time // quando o conteúdo atual começou a ser escrito
}

func newRotatingFile(path string, max int64) (*rotatingFile, error) {
	r := &rotatingFile{path: path, max: max, now: time.Now}
	if err := os.MkdirAll(filepath.Dir(path), logDirMode); err != nil {
		return nil, err
	}
	r.sweep()
	if err := r.open(); err != nil {
		return nil, err
	}
	return r, nil
}

// sweep aplica a retenção ao que sobrou de execuções anteriores.
func (r *rotatingFile) sweep() {
	now := r.now()
	if info, err := os.Stat(r.path + ".1"); err == nil && now.Sub(info.ModTime()) > logRotateAfter {
		_ = os.Remove(r.path + ".1")
	}
	if info, err := os.Stat(r.path); err == nil && now.Sub(info.ModTime()) > logMaxAge {
		_ = os.Truncate(r.path, 0)
	}
}

func (r *rotatingFile) open() error {
	f, err := os.OpenFile(r.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, logFileMode)
	if err != nil {
		return err
	}
	_ = f.Chmod(logFileMode) // arquivo criado por versões antigas pode estar mais aberto
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return err
	}
	r.f, r.size, r.born = f, info.Size(), r.now()
	if info.Size() > 0 {
		r.born = info.ModTime()
	}
	return nil
}

func (r *rotatingFile) rotate() error {
	r.f.Close()
	_ = os.Remove(r.path + ".1")
	_ = os.Rename(r.path, r.path+".1")
	return r.open()
}

func (r *rotatingFile) Write(p []byte) (int, error) {
	clean := maskLines(p)
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.size+int64(len(clean)) > r.max || r.now().Sub(r.born) > logRotateAfter {
		if err := r.rotate(); err != nil {
			return 0, err
		}
	}
	n, err := r.f.Write(clean)
	r.size += int64(n)
	if err != nil {
		return 0, err
	}
	return len(p), nil
}

// maskLines aplica redact.Text em cada linha, mantendo as quebras.
func maskLines(p []byte) []byte {
	lines := bytes.Split(p, []byte("\n"))
	for i, l := range lines {
		lines[i] = []byte(redact.Text(string(l)))
	}
	return bytes.Join(lines, []byte("\n"))
}

func (r *rotatingFile) Close() error {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.f.Close()
}
