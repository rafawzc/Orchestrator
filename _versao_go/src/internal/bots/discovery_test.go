package bots

import (
	"os"
	"path/filepath"
	"testing"
)

func write(t *testing.T, path, body string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestDiscover(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "bot_a", "bot.ahk"), "#Requires AutoHotkey v2")
	write(t, filepath.Join(dir, "bot_b", "lib.ahk"), "class Lib {\n}")
	write(t, filepath.Join(dir, "bot_b", "Main.ahk"), "#Requires AutoHotkey v2\n#Include lib.ahk\nMsgBox 1\nExitApp")
	write(t, filepath.Join(dir, "bot_c", "bot.json"), `{"id":"C","name":"Bot C","entry":"run.ahk","estimated_minutes_saved":25,"minutes_per_item":2,"timeout_seconds":60}`)
	write(t, filepath.Join(dir, "bot_c", "run.ahk"), "x")
	write(t, filepath.Join(dir, "bot_d", "bot.json"), `{"entry":"../bot_a/bot.ahk"}`)
	write(t, filepath.Join(dir, "_sdk", "x.ahk"), "x")
	write(t, filepath.Join(dir, "bot_a.backup-2026", "bot.ahk"), "x")
	write(t, filepath.Join(dir, "vazio", "leia.txt"), "x")

	seven := 7.0
	got := Discover(dir, Defaults{MinutesSaved: 15, TimeoutSec: 3600}, map[string]Settings{"C": {MinutesSaved: &seven}})
	byID := map[string]Bot{}
	for _, b := range got {
		byID[b.ID] = b
	}
	if len(got) != 3 {
		t.Fatalf("esperava 3 bots, veio %d: %+v", len(got), got)
	}
	if filepath.Base(byID["bot_b"].Entry) != "Main.ahk" {
		t.Errorf("entry do bot_b = %s", byID["bot_b"].Entry)
	}
	c := byID["C"]
	if c.Name != "Bot C" || c.MinutesSaved != 7 || c.MinutesPerItem != 2 || c.TimeoutSec != 60 {
		t.Errorf("bot C inesperado: %+v", c)
	}
	if byID["bot_a"].TimeoutSec != 3600 || byID["bot_a"].Type != "ahk" {
		t.Errorf("padrões não aplicados: %+v", byID["bot_a"])
	}
	if _, ok := byID["bot_d"]; ok {
		t.Errorf("bot_d com entry fora da pasta não deveria ser aceito")
	}
}
