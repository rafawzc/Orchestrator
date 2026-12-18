// Package bots descobre os bots dentro da pasta bots/ sem exigir cadastro.
package bots

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Bot descreve um bot descoberto. Os campos de ganho podem ser sobrescritos
// pela tela de Configurações (Settings), sem mexer na pasta do bot.
type Bot struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Description    string   `json:"description"`
	Version        string   `json:"version"`
	Type           string   `json:"type"`
	Path           string   `json:"path"`
	Entry          string   `json:"entry"`
	Command        []string `json:"command,omitempty"`
	MinutesSaved   float64  `json:"minutes_saved"`
	MinutesPerItem float64  `json:"minutes_per_item"`
	TimeoutSec     int      `json:"timeout_seconds"`
	CloseOnDone    bool     `json:"close_on_done"`
}

// Settings é o que o usuário ajusta pela interface para um bot.
type Settings struct {
	MinutesSaved   *float64 `json:"minutes_saved,omitempty"`
	MinutesPerItem *float64 `json:"minutes_per_item,omitempty"`
	TimeoutSec     *int     `json:"timeout_seconds,omitempty"`
}

type manifest struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Description    string   `json:"description"`
	Version        string   `json:"version"`
	Type           string   `json:"type"`
	Entry          string   `json:"entry"`
	Command        []string `json:"command"`
	MinutesSaved   *float64 `json:"estimated_minutes_saved"`
	MinutesPerItem *float64 `json:"minutes_per_item"`
	TimeoutSec     *int     `json:"timeout_seconds"`
	CloseOnDone    *bool    `json:"close_on_done"`
}

var entryNames = []string{"bot.ahk", "main.ahk", "bot.py", "main.py", "bot.bat", "bot.cmd", "bot.ps1", "bot.exe"}

// Defaults usados quando nem bot.json nem Settings dizem nada.
type Defaults struct {
	MinutesSaved float64
	TimeoutSec   int // 0 = sem limite
}

// Discover lista os bots de dir. Pastas que começam com "." ou "_" e cópias
// de backup (".backup") são ignoradas.
func Discover(dir string, def Defaults, overrides map[string]Settings) []Bot {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	seen := map[string]bool{}
	var out []Bot
	for _, e := range entries {
		name := e.Name()
		if !e.IsDir() || skipFolder(name) {
			continue
		}
		b, ok := load(filepath.Join(dir, name), def)
		if !ok || seen[b.ID] {
			continue
		}
		seen[b.ID] = true
		out = append(out, apply(b, overrides[b.ID]))
	}
	sort.Slice(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	return out
}

func skipFolder(name string) bool {
	return strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_") || strings.Contains(strings.ToLower(name), ".backup")
}

func apply(b Bot, s Settings) Bot {
	if s.MinutesSaved != nil && *s.MinutesSaved >= 0 {
		b.MinutesSaved = *s.MinutesSaved
	}
	if s.MinutesPerItem != nil && *s.MinutesPerItem >= 0 {
		b.MinutesPerItem = *s.MinutesPerItem
	}
	if s.TimeoutSec != nil && *s.TimeoutSec >= 0 {
		b.TimeoutSec = *s.TimeoutSec
	}
	return b
}

func load(folder string, def Defaults) (Bot, bool) {
	m := readManifest(folder)
	entry := findEntry(folder, m.Entry)
	if entry == "" && len(m.Command) == 0 {
		return Bot{}, false
	}
	base := filepath.Base(folder)
	b := Bot{
		ID:           firstNonEmpty(m.ID, base),
		Name:         firstNonEmpty(m.Name, base),
		Description:  m.Description,
		Version:      firstNonEmpty(m.Version, "1.0.0"),
		Path:         folder,
		Entry:        entry,
		Command:      m.Command,
		MinutesSaved: def.MinutesSaved,
		TimeoutSec:   def.TimeoutSec,
		CloseOnDone:  true,
	}
	b.Type = strings.ToLower(firstNonEmpty(m.Type, typeOf(entry)))
	if m.MinutesSaved != nil && *m.MinutesSaved >= 0 {
		b.MinutesSaved = *m.MinutesSaved
	}
	if m.MinutesPerItem != nil && *m.MinutesPerItem >= 0 {
		b.MinutesPerItem = *m.MinutesPerItem
	}
	if m.TimeoutSec != nil && *m.TimeoutSec >= 0 {
		b.TimeoutSec = *m.TimeoutSec
	}
	if m.CloseOnDone != nil {
		b.CloseOnDone = *m.CloseOnDone
	}
	return b, true
}

func readManifest(folder string) manifest {
	var m manifest
	raw, err := os.ReadFile(filepath.Join(folder, "bot.json"))
	if err != nil {
		return m
	}
	raw = []byte(strings.TrimPrefix(string(raw), "\ufeff"))
	if json.Unmarshal(raw, &m) != nil {
		return manifest{}
	}
	return m
}

func typeOf(entry string) string {
	switch strings.ToLower(filepath.Ext(entry)) {
	case ".py":
		return "python"
	case ".bat", ".cmd":
		return "bat"
	case ".ps1":
		return "powershell"
	case ".exe":
		return "exe"
	case "":
		return "command"
	default:
		return "ahk"
	}
}

func findEntry(folder, declared string) string {
	if declared != "" {
		p := filepath.Join(folder, declared)
		if isFile(p) && insideFolder(folder, p) {
			return p
		}
	}
	files, err := os.ReadDir(folder)
	if err != nil {
		return ""
	}
	byName := map[string]string{}
	var ahk, py []string
	for _, f := range files {
		if f.IsDir() {
			continue
		}
		lower := strings.ToLower(f.Name())
		byName[lower] = filepath.Join(folder, f.Name())
		switch filepath.Ext(lower) {
		case ".ahk":
			ahk = append(ahk, filepath.Join(folder, f.Name()))
		case ".py":
			py = append(py, filepath.Join(folder, f.Name()))
		}
	}
	for _, n := range entryNames {
		if p, ok := byName[n]; ok {
			return p
		}
	}
	if best := bestAHK(ahk); best != "" {
		return best
	}
	if len(py) > 0 {
		sort.Strings(py)
		return py[0]
	}
	return ""
}

// bestAHK escolhe o .ahk que parece ser o principal (e não uma biblioteca).
func bestAHK(files []string) string {
	best, bestScore := "", -1e9
	sort.Strings(files)
	for _, f := range files {
		if s := scoreAHK(f); s > bestScore {
			best, bestScore = f, s
		}
	}
	return best
}

func scoreAHK(path string) float64 {
	raw, err := os.ReadFile(path)
	if err != nil {
		return -1e9
	}
	if len(raw) > 8192 {
		raw = raw[:8192]
	}
	text := strings.ToLower(string(raw))
	score := 0.0
	for kw, pts := range map[string]float64{"#requires": 10, "#singleinstance": 5, "#include": 5} {
		if strings.Contains(text, kw) {
			score += pts
		}
	}
	for _, kw := range []string{"msgbox", " gui", "guishow", "fileappend", "sleep", "loop", "exitapp"} {
		if strings.Contains(text, kw) {
			score++
		}
	}
	if strings.Contains(text, "::") {
		score += 3
	}
	if strings.HasPrefix(strings.TrimSpace(text), "class ") {
		score -= 6
	}
	if info, err := os.Stat(path); err == nil {
		score += min(float64(info.Size())/4096, 4)
	}
	return score
}

func isFile(p string) bool {
	info, err := os.Stat(p)
	return err == nil && !info.IsDir()
}

func insideFolder(folder, p string) bool {
	rel, err := filepath.Rel(folder, p)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
