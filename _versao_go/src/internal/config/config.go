// Package config carrega as configurações do orquestrador com padrões seguros.
package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

const FileName = "orchestrator.json"

// Config é lida de config/orchestrator.json; todo campo ausente usa o padrão.
type Config struct {
	Port                   int      `json:"porta"`
	DiscoveryIntervalSec   int      `json:"descoberta_intervalo_segundos"`
	DefaultTimeoutSec      int      `json:"timeout_padrao_segundos"`
	HeartbeatToleranceSec  int      `json:"tolerancia_heartbeat_segundos"`
	DoneGraceSec           int      `json:"espera_apos_done_segundos"`
	DefaultMinutesSaved    float64  `json:"minutos_poupados_padrao"`
	HourlyCost             float64  `json:"valor_hora_reais"`
	DetailRetentionHours   int      `json:"retencao_detalhes_horas"`
	InboxRetentionDays     int      `json:"retencao_inbox_dias"`
	AggregateRetentionDays int      `json:"retencao_resumo_dias"`
	AHKPaths               []string `json:"ahk_caminhos"`

	Root       string `json:"-"`
	BotsDir    string `json:"-"`
	DataDir    string `json:"-"`
	ConfigDir  string `json:"-"`
	HandoffDir string `json:"-"`
	ToolsDir   string `json:"-"`
}

func defaults(root string) Config {
	return Config{
		Port:                   8471,
		DiscoveryIntervalSec:   30,
		DefaultTimeoutSec:      3600,
		HeartbeatToleranceSec:  180,
		DoneGraceSec:           3,
		DefaultMinutesSaved:    0,
		HourlyCost:             0,
		DetailRetentionHours:   24,
		InboxRetentionDays:     7,
		AggregateRetentionDays: 7,
		AHKPaths: []string{
			`C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe`,
			`C:\Program Files\AutoHotkey\v2\AutoHotkey.exe`,
			`C:\Program Files\AutoHotkey\AutoHotkey64.exe`,
			`C:\Program Files\AutoHotkey\AutoHotkey.exe`,
		},
		Root:       root,
		BotsDir:    filepath.Join(root, "bots"),
		DataDir:    filepath.Join(root, "data"),
		ConfigDir:  filepath.Join(root, "config"),
		HandoffDir: filepath.Join(root, "handoff"),
		ToolsDir:   filepath.Join(root, "tools"),
	}
}

// Load lê config/orchestrator.json dentro de root. Arquivo ausente não é erro.
func Load(root string) (Config, error) {
	cfg := defaults(root)
	raw, err := os.ReadFile(filepath.Join(cfg.ConfigDir, FileName))
	if errors.Is(err, os.ErrNotExist) {
		return cfg, nil
	}
	if err != nil {
		return cfg, fmt.Errorf("lendo %s: %w", FileName, err)
	}
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return defaults(root), fmt.Errorf("%s inválido: %w", FileName, err)
	}
	return sanitize(cfg, defaults(root)), nil
}

func sanitize(c, d Config) Config {
	if c.Port <= 0 || c.Port > 65535 {
		c.Port = d.Port
	}
	if c.DiscoveryIntervalSec < 5 {
		c.DiscoveryIntervalSec = d.DiscoveryIntervalSec
	}
	// 0 significa "sem limite".
	if c.DefaultTimeoutSec < 0 {
		c.DefaultTimeoutSec = d.DefaultTimeoutSec
	}
	if c.HeartbeatToleranceSec <= 0 {
		c.HeartbeatToleranceSec = d.HeartbeatToleranceSec
	}
	if c.DoneGraceSec < 0 {
		c.DoneGraceSec = d.DoneGraceSec
	}
	if c.DefaultMinutesSaved < 0 {
		c.DefaultMinutesSaved = d.DefaultMinutesSaved
	}
	if c.HourlyCost < 0 {
		c.HourlyCost = 0
	}
	if c.DetailRetentionHours <= 0 {
		c.DetailRetentionHours = d.DetailRetentionHours
	}
	if c.InboxRetentionDays <= 0 {
		c.InboxRetentionDays = d.InboxRetentionDays
	}
	if c.AggregateRetentionDays <= 0 {
		c.AggregateRetentionDays = d.AggregateRetentionDays
	}
	return c
}

func (c Config) DetailRetention() time.Duration {
	return time.Duration(c.DetailRetentionHours) * time.Hour
}

// InboxRetention é por quanto tempo um arquivo esquecido na inbox é mantido.
func (c Config) InboxRetention() time.Duration {
	return time.Duration(c.InboxRetentionDays) * 24 * time.Hour
}

// Save grava a configuração editável (usado pela tela de Configurações).
func (c Config) Save() error {
	raw, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	return WriteFileAtomic(filepath.Join(c.ConfigDir, FileName), raw)
}

// WriteFileAtomic grava em um .tmp e renomeia, para nunca deixar arquivo pela metade.
func WriteFileAtomic(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tmp-*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	_ = tmp.Chmod(0o600)
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		os.Remove(name)
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		os.Remove(name)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(name)
		return err
	}
	if err := os.Rename(name, path); err != nil {
		os.Remove(name)
		return err
	}
	return nil
}
