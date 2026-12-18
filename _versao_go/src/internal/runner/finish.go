package runner

import (
	"fmt"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/store"
)

func (m *Manager) finish(r *run, waitErr error) {
	r.mu.Lock()
	e := r.exec
	e.Items, e.ItemsFailed = r.items, r.itemsFailed
	ended := m.now()
	e.EndedAt = &ended
	e.DurationMs = ended.Sub(r.started).Milliseconds()
	code := -1
	if r.cmd.ProcessState != nil {
		code = r.cmd.ProcessState.ExitCode()
	}
	e.ExitCode = &code
	e.Status = outcome(r, code)
	if r.doneSignal != nil && r.doneSignal.text != "" {
		e.Note = r.doneSignal.text
	}
	bot := r.bot
	r.mu.Unlock()

	e.MinutesSaved, e.GainKind = Gain(bot, e)
	m.st.FinishExecution(e)
	if saved, ok := m.st.Execution(e.ID); ok {
		e = saved // versão guardada: já passou pela máscara de dados pessoais
	}
	msg := fmt.Sprintf("Finalizado: %s em %s", statusLabel(e.Status), formatDuration(e.DurationMs))
	if e.Items > 0 {
		msg += fmt.Sprintf(", %d itens", e.Items)
	}
	if waitErr != nil && code == -1 {
		msg += " (" + waitErr.Error() + ")"
	}
	level := "INFO"
	if e.Status != store.StatusSuccess && e.Status != store.StatusStopped {
		level = "ERROR"
		a := m.st.RaiseAlert(store.Alert{BotID: e.BotID, Kind: e.Status, Title: e.BotName + ": " + statusLabel(e.Status), Detail: fmt.Sprintf("Código de saída %d após %s", code, formatDuration(e.DurationMs))})
		m.pub.Publish("alert", a)
	}
	m.log(e, level, msg)

	m.mu.Lock()
	if m.running[e.BotID] == r {
		delete(m.running, e.BotID)
	}
	m.mu.Unlock()
	m.publishStatus(e)
	close(r.done)
}

func outcome(r *run, code int) string {
	switch {
	case r.doneSignal != nil && r.doneSignal.doneOK:
		return store.StatusSuccess
	case r.doneSignal != nil:
		return store.StatusFailed
	case r.timedOut:
		return store.StatusTimeout
	case r.stopReq:
		return store.StatusStopped
	case code == 0:
		return store.StatusSuccess
	}
	return store.StatusFailed
}

// Gain calcula os minutos poupados. Se o bot tem minutos por item, só vale o
// ganho medido (itens informados x minutos por item; sem itens, zero, para não
// inventar ganho). Sem minutos por item, vale o estimado: minutos fixos por
// execução com sucesso.
func Gain(b bots.Bot, e store.Execution) (float64, string) {
	if b.MinutesPerItem > 0 {
		if e.Items > 0 {
			return float64(e.Items) * b.MinutesPerItem, store.GainMeasured
		}
		return 0, ""
	}
	if e.Status == store.StatusSuccess && b.MinutesSaved > 0 {
		return b.MinutesSaved, store.GainEstimated
	}
	return 0, ""
}

func statusLabel(s string) string {
	switch s {
	case store.StatusSuccess:
		return "sucesso"
	case store.StatusFailed:
		return "falha"
	case store.StatusTimeout:
		return "tempo esgotado"
	case store.StatusStopped:
		return "parado"
	case store.StatusInfraError:
		return "erro ao iniciar"
	}
	return s
}

func formatDuration(ms int64) string {
	d := time.Duration(ms) * time.Millisecond
	switch {
	case d < time.Minute:
		return fmt.Sprintf("%ds", int(d.Seconds()))
	case d < time.Hour:
		return fmt.Sprintf("%dmin %ds", int(d.Minutes()), int(d.Seconds())%60)
	}
	return fmt.Sprintf("%dh %dmin", int(d.Hours()), int(d.Minutes())%60)
}
