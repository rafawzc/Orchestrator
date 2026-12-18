package bots

import (
	"path/filepath"
	"sync"
	"testing"

	"orchestrator/internal/config"
)

func TestTimeoutZeroMeansNoLimit(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "m", "bot.json"), `{"entry":"a.ahk","timeout_seconds":0}`)
	write(t, filepath.Join(dir, "m", "a.ahk"), "x")
	write(t, filepath.Join(dir, "s", "bot.ahk"), "x")
	zero := 0
	got := Discover(dir, Defaults{TimeoutSec: 3600}, map[string]Settings{"s": {TimeoutSec: &zero}})
	by := map[string]Bot{}
	for _, b := range got {
		by[b.ID] = b
	}
	if by["m"].TimeoutSec != 0 {
		t.Errorf("manifest com 0 deveria virar sem limite: %d", by["m"].TimeoutSec)
	}
	if by["s"].TimeoutSec != 0 {
		t.Errorf("settings com 0 deveria virar sem limite: %d", by["s"].TimeoutSec)
	}
}

func TestCatalogRefreshConcurrentWithSave(t *testing.T) {
	root := t.TempDir()
	write(t, filepath.Join(root, "bots", "a", "bot.ahk"), "x")
	cfg := config.Config{BotsDir: filepath.Join(root, "bots"), ConfigDir: filepath.Join(root, "config")}
	c, err := NewCatalog(cfg)
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(2)
		go func() { defer wg.Done(); c.Refresh() }()
		go func(i int) {
			defer wg.Done()
			v := float64(i)
			_ = c.SaveSettings("a", Settings{MinutesSaved: &v})
		}(i)
	}
	wg.Wait()
	c.Refresh()
	b, _ := c.Lookup("a")
	if want := c.SettingsFor("a").MinutesSaved; want == nil || b.MinutesSaved != *want {
		t.Errorf("lista fora de sincronia com ajustes: %+v", b)
	}
}
