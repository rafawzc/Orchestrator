package store

import (
	"strings"
	"testing"
	"time"
)

func TestAlertDetailIsRedactedAndTruncated(t *testing.T) {
	c := &clock{time.Date(2026, 12, 18, 10, 0, 0, 0, time.Local)}
	s := open(t, t.TempDir(), c)
	a := s.RaiseAlert(Alert{BotID: "a", Kind: "erro", Title: "t",
		Detail: "cliente joao@x.com cpf 123.456.789-09 pagou R$ 1.234,56 " + strings.Repeat("z", 800)})
	for _, bad := range []string{"joao@x.com", "123.456.789-09", "1.234,56"} {
		if strings.Contains(a.Detail, bad) {
			t.Errorf("detalhe vazou %q: %s", bad, a.Detail)
		}
	}
	if len([]rune(a.Detail)) > 520 {
		t.Errorf("detalhe não truncado: %d", len(a.Detail))
	}
	if got := s.Alerts(); len(got) != 1 || strings.Contains(got[0].Detail, "joao@x.com") {
		t.Fatalf("alertas: %+v", got)
	}
}

func TestLongLogMessageTruncated(t *testing.T) {
	c := &clock{time.Date(2026, 12, 18, 10, 0, 0, 0, time.Local)}
	s := open(t, t.TempDir(), c)
	s.AddLogs([]LogEntry{{BotID: "a", Level: "info", Msg: strings.Repeat("x", 100000)}})
	if got := s.Logs(LogQuery{}); len(got) != 1 || len(got[0].Msg) > 5000 {
		t.Fatalf("msg não truncada: %d", len(got[0].Msg))
	}
}
