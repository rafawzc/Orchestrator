package config

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func writeCfg(t *testing.T, root, body string) {
	t.Helper()
	dir := filepath.Join(root, "config")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, FileName), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestDefaults(t *testing.T) {
	cfg, err := Load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if cfg.DefaultMinutesSaved != 0 {
		t.Errorf("ganho padrão deve ser 0, veio %v", cfg.DefaultMinutesSaved)
	}
	if cfg.InboxRetentionDays != 7 || cfg.DefaultTimeoutSec != 3600 {
		t.Errorf("padrões errados: %+v", cfg)
	}
}

func TestTimeoutZeroMeansNoLimit(t *testing.T) {
	root := t.TempDir()
	writeCfg(t, root, `{"timeout_padrao_segundos":0,"retencao_inbox_dias":3}`)
	cfg, err := Load(root)
	if err != nil {
		t.Fatal(err)
	}
	if cfg.DefaultTimeoutSec != 0 || cfg.InboxRetentionDays != 3 {
		t.Errorf("0 deveria ser preservado: %+v", cfg)
	}
	writeCfg(t, root, `{"timeout_padrao_segundos":-5,"retencao_inbox_dias":0}`)
	cfg, _ = Load(root)
	if cfg.DefaultTimeoutSec != 3600 || cfg.InboxRetentionDays != 7 {
		t.Errorf("inválidos deveriam voltar ao padrão: %+v", cfg)
	}
}

func TestWriteFileAtomicPrivate(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("permissões POSIX")
	}
	p := filepath.Join(t.TempDir(), "sub", "a.json")
	if err := WriteFileAtomic(p, []byte("{}")); err != nil {
		t.Fatal(err)
	}
	fi, _ := os.Stat(p)
	di, _ := os.Stat(filepath.Dir(p))
	if fi.Mode().Perm() != 0o600 || di.Mode().Perm() != 0o700 {
		t.Errorf("permissões: arquivo %v pasta %v", fi.Mode().Perm(), di.Mode().Perm())
	}
}
