package web

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"orchestrator/internal/store"
)

func addBot(t *testing.T, x *harness, id, manifest, entryFile string) {
	t.Helper()
	dir := filepath.Join(x.cfg.BotsDir, id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if manifest != "" {
		os.WriteFile(filepath.Join(dir, "bot.json"), []byte(manifest), 0o644)
	}
	if entryFile != "" {
		os.WriteFile(filepath.Join(dir, entryFile), []byte("x"), 0o644)
	}
	if rec := x.do("POST", "/api/bots/refresh", "", nil); rec.Code != 200 {
		t.Fatalf("refresh = %d", rec.Code)
	}
}

func TestStartSemAutoHotkeyDevolve422SemCaminhos(t *testing.T) {
	x := newHarness(t)
	t.Setenv("PATH", t.TempDir())
	addBot(t, x, "ahkbot", "", "bot.ahk")
	rec := x.do("POST", "/api/bots/ahkbot/start", "", nil)
	if rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
	if !strings.Contains(rec.Body.String(), "AutoHotkey") || strings.Contains(rec.Body.String(), x.cfg.Root) {
		t.Fatalf("mensagem inesperada: %s", rec.Body)
	}
}

func TestStartDuranteEncerramentoDevolve503(t *testing.T) {
	x := newHarness(t)
	x.mgr.StopAll()
	if rec := x.do("POST", "/api/bots/fake/start", "", nil); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestMoveArquivoExistenteDevolve409(t *testing.T) {
	x := newHarness(t)
	if rec := upload(x, "a.csv"); rec.Code != 200 {
		t.Fatalf("upload = %d", rec.Code)
	}
	errDir := filepath.Join(x.cfg.HandoffDir, "fake", "error")
	os.MkdirAll(errDir, 0o700)
	os.WriteFile(filepath.Join(errDir, "a.csv"), []byte("x"), 0o600)
	rec := x.do("POST", "/api/handoff/fake/move", `{"from":"error","to":"inbox","name":"a.csv"}`, nil)
	if rec.Code != http.StatusConflict {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
}

func TestUploadDuplicadoDevolve409(t *testing.T) {
	x := newHarness(t)
	if rec := upload(x, "b.csv"); rec.Code != 200 {
		t.Fatalf("upload = %d", rec.Code)
	}
	if rec := upload(x, "b.csv"); rec.Code != http.StatusConflict {
		t.Fatalf("segundo upload = %d body=%s", rec.Code, rec.Body)
	}
}

func TestSettingsTimeoutZeroEhSemLimite(t *testing.T) {
	x := newHarness(t)
	var v BotView
	decode(t, x.do("PUT", "/api/bots/fake/settings", `{"timeout_seconds":0}`, nil), &v)
	if v.TimeoutSec != 0 {
		t.Fatalf("timeout = %d", v.TimeoutSec)
	}
	for _, body := range []string{`{"timeout_seconds":-1}`, `{"timeout_seconds":604801}`} {
		if rec := x.do("PUT", "/api/bots/fake/settings", body, nil); rec.Code != http.StatusBadRequest {
			t.Errorf("%s = %d", body, rec.Code)
		}
	}
	if rec := x.do("PUT", "/api/bots/fake/settings", `{"timeout_seconds":604800}`, nil); rec.Code != 200 {
		t.Errorf("7 dias deveria valer: %d", rec.Code)
	}
}

func TestCadeiaNomeDuplicadoDevolve409(t *testing.T) {
	x := newHarness(t)
	if rec := x.do("POST", "/api/chains", `{"name":"Dia","steps":["fake"]}`, nil); rec.Code != 200 {
		t.Fatalf("criar = %d", rec.Code)
	}
	if rec := x.do("POST", "/api/chains", `{"name":" dia ","steps":["fake"]}`, nil); rec.Code != http.StatusConflict {
		t.Fatalf("duplicado = %d", rec.Code)
	}
}

func TestSystemInfoCamposNovos(t *testing.T) {
	x := newHarness(t)
	var si SystemInfo
	decode(t, x.do("GET", "/api/system", "", nil), &si)
	if si.InboxRetentionDays != x.cfg.InboxRetentionDays || si.InboxRetentionDays <= 0 {
		t.Fatalf("inbox_retention_days = %d", si.InboxRetentionDays)
	}
	if si.PersistError != "" || si.ConfigWarning != "" {
		t.Fatalf("sem problemas esperados: %+v", si)
	}
}

func TestSSELimitaAssinantes(t *testing.T) {
	x := newHarness(t)
	srv := httptest.NewServer(x.h)
	defer srv.Close()
	open := func() *http.Response {
		req, _ := http.NewRequest("GET", srv.URL+"/api/events", nil)
		req.Host = "127.0.0.1:" + itoa(x.port)
		req.Header.Set("Authorization", "Bearer "+testToken)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}
	var open10 []*http.Response
	for i := 0; i < maxSubscribers; i++ {
		resp := open()
		if resp.StatusCode != 200 {
			t.Fatalf("assinante %d = %d", i, resp.StatusCode)
		}
		open10 = append(open10, resp)
	}
	over := open()
	if over.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("o %dº assinante deveria receber 503, veio %d", maxSubscribers+1, over.StatusCode)
	}
	over.Body.Close()
	open10[0].Body.Close() // libera um lugar
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		resp := open()
		resp.Body.Close()
		if resp.StatusCode == 200 {
			for _, r := range open10[1:] {
				r.Body.Close()
			}
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatal("vaga não foi liberada")
}

func TestHubPublishSemAssinantes(t *testing.T) {
	h := NewHub()
	h.Publish("x", map[string]int{"a": 1}) // não deve travar nem falhar
	ch, ok := h.subscribe()
	if !ok {
		t.Fatal("subscribe falhou")
	}
	h.Publish("x", 1)
	select {
	case <-ch:
	case <-time.After(time.Second):
		t.Fatal("evento não chegou")
	}
	h.unsubscribe(ch)
}

func TestGainMode(t *testing.T) {
	day := time.Now().In(time.Local).Format("2006-01-02")
	cases := []struct {
		name string
		stat store.DayStat
		want string
	}{
		{"nenhum", store.DayStat{Runs: 1}, ""},
		{"medido", store.DayStat{MinutesMeasured: 4}, "medido"},
		{"estimado", store.DayStat{MinutesEstimated: 4}, "estimado"},
		{"misto", store.DayStat{MinutesMeasured: 1, MinutesEstimated: 1}, "misto"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			ov := BuildOverview(map[string]map[string]store.DayStat{day: {"b": c.stat}}, nil, 7, 0, time.Now())
			if len(ov.Bots) != 1 || ov.Bots[0].GainMode != c.want {
				t.Fatalf("gain_mode = %+v", ov.Bots)
			}
			if ov.GainMode != c.want {
				t.Fatalf("gain_mode geral = %q", ov.GainMode)
			}
		})
	}
}

func TestOverviewMediaIncluiInterrompidas(t *testing.T) {
	now := time.Now()
	yesterday := now.In(time.Local).AddDate(0, 0, -1).Format("2006-01-02")
	stats := map[string]map[string]store.DayStat{yesterday: {"b": {Runs: 4, Interrupted: 2}}}
	ov := BuildOverview(stats, nil, 3, 0, now) // anteriores: 2 dias
	if ov.PreviousAvg.Interrupted != 1 || ov.PreviousAvg.Runs != 2 {
		t.Fatalf("média = %+v", ov.PreviousAvg)
	}
}
