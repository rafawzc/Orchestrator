package bots

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"orchestrator/internal/config"
)

// Catalog mantém a lista atual de bots e os ajustes feitos pela interface
// (guardados em config/bot_settings.json, fora das pastas dos bots).
type Catalog struct {
	dir          string
	settingsFile string
	def          Defaults

	// refreshMu serializa Discover+atribuição para que uma releitura antiga
	// nunca sobrescreva uma mais nova (ex.: durante SaveSettings).
	refreshMu sync.Mutex
	mu        sync.RWMutex
	list      []Bot
	settings  map[string]Settings
}

func NewCatalog(cfg config.Config) (*Catalog, error) {
	c := &Catalog{
		dir:          cfg.BotsDir,
		settingsFile: filepath.Join(cfg.ConfigDir, "bot_settings.json"),
		def:          Defaults{MinutesSaved: cfg.DefaultMinutesSaved, TimeoutSec: cfg.DefaultTimeoutSec},
		settings:     map[string]Settings{},
	}
	raw, err := os.ReadFile(c.settingsFile)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("lendo bot_settings.json: %w", err)
	}
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &c.settings); err != nil {
			return nil, fmt.Errorf("bot_settings.json inválido: %w", err)
		}
	}
	c.Refresh()
	return c, nil
}

// Refresh relê a pasta bots/.
func (c *Catalog) Refresh() []Bot {
	c.refreshMu.Lock()
	defer c.refreshMu.Unlock()
	c.mu.RLock()
	settings := c.settings
	c.mu.RUnlock()
	list := Discover(c.dir, c.def, settings)
	c.mu.Lock()
	c.list = list
	c.mu.Unlock()
	return list
}

func (c *Catalog) List() []Bot {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return append([]Bot(nil), c.list...)
}

func (c *Catalog) Lookup(id string) (Bot, bool) {
	for _, b := range c.List() {
		if b.ID == id {
			return b, true
		}
	}
	return Bot{}, false
}

// SaveSettings grava os ajustes de um bot e recarrega o catálogo.
func (c *Catalog) SaveSettings(id string, s Settings) error {
	if _, ok := c.Lookup(id); !ok {
		return errors.New("bot não encontrado")
	}
	c.mu.Lock()
	next := make(map[string]Settings, len(c.settings)+1)
	for k, v := range c.settings {
		next[k] = v
	}
	next[id] = s
	raw, err := json.MarshalIndent(next, "", "  ")
	if err == nil {
		err = config.WriteFileAtomic(c.settingsFile, raw)
	}
	if err == nil {
		c.settings = next
	}
	c.mu.Unlock()
	if err != nil {
		return fmt.Errorf("salvando ajustes: %w", err)
	}
	c.Refresh()
	return nil
}

// SettingsFor devolve os ajustes salvos de um bot (vazio se não houver).
func (c *Catalog) SettingsFor(id string) Settings {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.settings[id]
}
