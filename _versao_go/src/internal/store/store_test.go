package store

import (
	"testing"
	"time"
)

type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

func open(t *testing.T, dir string, c *clock) *Store {
	t.Helper()
	s, err := Open(Options{Dir: dir, DetailTTL: 24 * time.Hour, StatsDays: 7, Now: c.now})
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestLogsAreRedactedFilteredAndPersisted(t *testing.T) {
	dir := t.TempDir()
	c := &clock{time.Date(2026, 12, 18, 10, 0, 0, 0, time.Local)}
	s := open(t, dir, c)
	s.AddLogs([]LogEntry{
		{BotID: "a", Level: "info", Msg: "enviando para ana@x.com"},
		{BotID: "b", Level: "error", Msg: "falhou"},
	})
	got := s.Logs(LogQuery{BotID: "a"})
	if len(got) != 1 || got[0].Msg != "enviando para [email]" {
		t.Fatalf("log não mascarado/filtrado: %+v", got)
	}
	if got := s.Logs(LogQuery{Level: "ERROR"}); len(got) != 1 || got[0].BotID != "b" {
		t.Fatalf("filtro de nível falhou: %+v", got)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	reopened := open(t, dir, c)
	if got := reopened.Logs(LogQuery{}); len(got) != 2 {
		t.Fatalf("esperava 2 logs após reabrir, veio %d", len(got))
	}
}

func TestRetention(t *testing.T) {
	dir := t.TempDir()
	c := &clock{time.Date(2026, 12, 10, 10, 0, 0, 0, time.Local)}
	s := open(t, dir, c)
	s.AddLogs([]LogEntry{{BotID: "a", Msg: "velho"}})
	e := s.StartExecution(Execution{BotID: "a"})
	e.Status = StatusSuccess
	e.MinutesSaved = 10
	s.FinishExecution(e)
	s.RaiseAlert(Alert{BotID: "a", Title: "x"})

	c.t = c.t.Add(25 * time.Hour)
	s.Prune()
	if n := len(s.Logs(LogQuery{})); n != 0 {
		t.Errorf("logs deveriam sumir após 24h, restam %d", n)
	}
	if n := len(s.Executions("", 0)); n != 0 {
		t.Errorf("execuções deveriam sumir após 24h, restam %d", n)
	}
	if n := len(s.Alerts()); n != 0 {
		t.Errorf("alertas deveriam sumir após 24h, restam %d", n)
	}
	if len(s.Stats()) != 1 {
		t.Errorf("resumo do dia deveria continuar")
	}
	c.t = c.t.AddDate(0, 0, 7)
	s.Prune()
	if len(s.Stats()) != 0 {
		t.Errorf("resumo deveria sumir após 7 dias")
	}
}

func TestStatsAndInterruptedRecovery(t *testing.T) {
	dir := t.TempDir()
	c := &clock{time.Date(2026, 12, 18, 10, 0, 0, 0, time.Local)}
	s := open(t, dir, c)
	ok := s.StartExecution(Execution{BotID: "a"})
	ok.Status, ok.Items, ok.MinutesSaved, ok.GainKind, ok.DurationMs = StatusSuccess, 10, 20, GainMeasured, 5000
	s.FinishExecution(ok)
	bad := s.StartExecution(Execution{BotID: "a"})
	bad.Status = StatusFailed
	s.FinishExecution(bad)
	s.StartExecution(Execution{BotID: "b"}) // fica "running"

	st := s.Stats()["2026-12-18"]["a"]
	if st.Runs != 2 || st.Success != 1 || st.Failed != 1 || st.Items != 10 || st.MinutesMeasured != 20 {
		t.Fatalf("resumo errado: %+v", st)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	reopened := open(t, dir, c)
	last, _ := reopened.LastExecution("b")
	if last.Status != StatusInterrupted {
		t.Fatalf("execução em andamento deveria virar interrupted, veio %s", last.Status)
	}
	if st := reopened.Stats()["2026-12-18"]["b"]; st.Interrupted != 1 || st.Runs != 1 {
		t.Fatalf("interrompida deveria entrar no resumo do dia: %+v", st)
	}
}
