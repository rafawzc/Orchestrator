package runner

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"
	"unicode/utf8"

	"orchestrator/internal/store"
)

func (m *Manager) readOutput(r *run, src io.Reader, done chan<- struct{}) {
	defer close(done)
	lines := make(chan string, 1000)
	go func() {
		defer close(lines)
		readLines(src, func(text string) { lines <- text })
		_, _ = io.Copy(io.Discard, src)
	}()
	var batch []store.LogEntry
	ticker := time.NewTicker(flushEvery)
	defer ticker.Stop()
	flush := func() {
		if len(batch) == 0 {
			return
		}
		for _, l := range m.st.AddLogs(batch) {
			m.pub.Publish("log", l)
		}
		batch = nil
	}
	for {
		select {
		case line, ok := <-lines:
			if !ok {
				flush()
				return
			}
			if entry, keep := m.handle(r, line); keep {
				batch = append(batch, entry)
			}
			if len(batch) >= flushMaxLines {
				flush()
			}
		case <-ticker.C:
			flush()
		}
	}
}

// readLines lê o stdout do bot linha a linha. Cada linha é acumulada inteira
// (até maxLineBytes; o excesso da mesma linha é descartado) antes de decodificar
// e entregar a emit, para nunca separar nem mascarar meia linha.
func readLines(src io.Reader, emit func(string)) {
	br := bufio.NewReaderSize(src, 4096)
	var line []byte
	truncated := false
	for {
		chunk, err := br.ReadSlice('\n')
		if room := maxLineBytes - len(line); room >= len(chunk) {
			line = append(line, chunk...)
		} else {
			if room > 0 {
				line = append(line, chunk[:room]...)
			}
			truncated = true
		}
		if errors.Is(err, bufio.ErrBufferFull) {
			continue
		}
		if len(line) > 0 {
			if truncated {
				line = trimPartialRune(line)
			}
			text := strings.TrimRight(decode(line), "\r\n")
			if truncated {
				text += " …[linha truncada]"
			}
			if strings.TrimSpace(text) != "" {
				emit(text)
			}
		}
		line, truncated = line[:0], false
		if err != nil {
			return
		}
	}
}

// trimPartialRune remove um caractere UTF-8 cortado ao meio no fim do corte.
func trimPartialRune(b []byte) []byte {
	for i := 1; i <= utf8.UTFMax && i <= len(b); i++ {
		if utf8.RuneStart(b[len(b)-i]) {
			if !utf8.FullRune(b[len(b)-i:]) {
				return b[:len(b)-i]
			}
			break
		}
	}
	return b
}

// handle aplica uma linha do bot; devolve o log a guardar (se houver).
func (m *Manager) handle(r *run, line string) (store.LogEntry, bool) {
	msg := parse(line)
	r.mu.Lock()
	e := r.exec
	r.mu.Unlock()
	entry := store.LogEntry{BotID: e.BotID, ExecID: e.ID, Level: msg.level, Msg: msg.text, Source: "bot", TS: m.now()}
	switch msg.kind {
	case kindHeartbeat:
		r.mu.Lock()
		r.lastBeat, r.beatAlerted = m.now(), false
		r.mu.Unlock()
		return entry, false
	case kindState:
		if err := m.st.SetBotState(e.BotID, msg.key, msg.value); err != nil {
			entry.Level, entry.Source = "WARN", "orchestrator"
			entry.Msg = "ORCH_STATE_SET ignorado: " + err.Error()
			return entry, true
		}
		return entry, false
	case kindItems, kindItemsFailed:
		return m.countItems(r, e, msg, entry)
	case kindDone:
		m.onDone(r, msg)
		entry.Level, entry.Source = "INFO", "orchestrator"
		entry.Msg = "Bot avisou que terminou"
		if msg.text != "" {
			entry.Msg += ": " + msg.text
		}
		return entry, true
	case kindLog:
		entry.Source = "sdk"
	}
	return m.limitLogs(r, entry)
}

// countItems soma itens ao total da execução, respeitando o teto maxItemsPerRun.
func (m *Manager) countItems(r *run, e store.Execution, msg message, entry store.LogEntry) (store.LogEntry, bool) {
	r.mu.Lock()
	target := &r.items
	if msg.kind == kindItemsFailed {
		target = &r.itemsFailed
	}
	capped := false
	if *target+msg.count > maxItemsPerRun {
		*target, capped = maxItemsPerRun, true
	} else {
		*target += msg.count
	}
	firstCap := capped && !r.itemsCapped
	r.itemsCapped = r.itemsCapped || capped
	items, failed := r.items, r.itemsFailed
	r.mu.Unlock()
	m.pub.Publish("progress", map[string]any{"bot_id": e.BotID, "execution_id": e.ID, "items": items, "items_failed": failed})
	if firstCap {
		entry.Level, entry.Source = "WARN", "orchestrator"
		entry.Msg = fmt.Sprintf("Contagem de itens limitada a %d por execução", maxItemsPerRun)
		return entry, true
	}
	return entry, false
}

// limitLogs impede que um bot tagarela encha o armazenamento: depois do limite,
// avisa uma vez e descarta o texto (o protocolo ORCH_* continua sendo processado).
func (m *Manager) limitLogs(r *run, entry store.LogEntry) (store.LogEntry, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.logCount < m.maxLogs {
		r.logCount++
		return entry, true
	}
	if r.logLimitHit {
		return entry, false
	}
	r.logLimitHit = true
	entry.Level, entry.Source = "WARN", "orchestrator"
	entry.Msg = "limite de logs atingido: o restante da saída de texto será descartado"
	return entry, true
}

func (m *Manager) onDone(r *run, msg message) {
	r.mu.Lock()
	if r.doneSignal != nil {
		r.mu.Unlock()
		return
	}
	r.doneSignal = &msg
	closeIt := r.bot.CloseOnDone
	r.mu.Unlock()
	if !closeIt {
		return
	}
	grace := time.Duration(m.cfg.DoneGraceSec) * time.Second
	time.AfterFunc(grace, func() { m.terminate(r) })
}
