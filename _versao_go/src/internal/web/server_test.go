package web

import (
	"bytes"
	"context"
	"encoding/json"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/textproto"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/chains"
	"orchestrator/internal/config"
	"orchestrator/internal/runner"
	"orchestrator/internal/store"
)

const testToken = "tok-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

type harness struct {
	h    http.Handler
	cfg  config.Config
	port int
	hub  *Hub
	mgr  *runner.Manager
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	root := t.TempDir()
	cfg, err := config.Load(root)
	if err != nil {
		t.Fatal(err)
	}
	cfg.DoneGraceSec = 0
	botDir := filepath.Join(root, "bots", "fake")
	if err := os.MkdirAll(botDir, 0o755); err != nil {
		t.Fatal(err)
	}
	script := "echo ORCH_LOG INFO oi\nsleep 30\n"
	if err := os.WriteFile(filepath.Join(botDir, "run.sh"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	manifest := `{"id":"fake","name":"Fake","command":["sh","run.sh"],"minutes_per_item":2}`
	if err := os.WriteFile(filepath.Join(botDir, "bot.json"), []byte(manifest), 0o644); err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(store.Options{Dir: cfg.DataDir, DetailTTL: 24 * time.Hour, StatsDays: 7})
	if err != nil {
		t.Fatal(err)
	}
	cat, err := bots.NewCatalog(cfg)
	if err != nil {
		t.Fatal(err)
	}
	hub := NewHub()
	mgr := runner.New(cfg, st, hub, cat.Lookup)
	ch, err := chains.New(cfg, st, mgr, hub)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		mgr.StopAll()
		time.Sleep(200 * time.Millisecond)
		st.Close()
	})
	h := New(Deps{Config: cfg, Catalog: cat, Store: st, Runner: mgr, Chains: ch, Hub: hub, Version: "test", Token: testToken, Shutdown: func() {}})
	return &harness{h: h, cfg: cfg, port: cfg.Port, hub: hub, mgr: mgr}
}

func (x *harness) do(method, path string, body string, mutate func(*http.Request)) *httptest.ResponseRecorder {
	var rd *bytes.Reader
	if body != "" {
		rd = bytes.NewReader([]byte(body))
	} else {
		rd = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, path, rd)
	req.Host = "127.0.0.1:" + itoa(x.port)
	req.Header.Set("Authorization", "Bearer "+testToken)
	if method != http.MethodGet {
		req.Header.Set("X-Orch", "1")
	}
	if mutate != nil {
		mutate(req)
	}
	rec := httptest.NewRecorder()
	x.h.ServeHTTP(rec, req)
	return rec
}

func itoa(n int) string { b, _ := json.Marshal(n); return string(b) }

func TestHostInvalidoRecusado(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/api/system", "", func(r *http.Request) { r.Host = "evil.example.com" })
	if rec.Code != http.StatusMisdirectedRequest && rec.Code != http.StatusForbidden {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestPostSemXOrch(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/bots/refresh", "", func(r *http.Request) { r.Header.Del("X-Orch") })
	if rec.Code != http.StatusForbidden {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestOriginEstranho(t *testing.T) {
	x := newHarness(t)
	rec := x.do("POST", "/api/bots/refresh", "", func(r *http.Request) { r.Header.Set("Origin", "http://evil.example.com") })
	if rec.Code != http.StatusForbidden {
		t.Fatalf("status = %d", rec.Code)
	}
	ok := x.do("POST", "/api/bots/refresh", "", func(r *http.Request) { r.Header.Set("Origin", "http://localhost:"+itoa(x.port)) })
	if ok.Code != http.StatusOK {
		t.Fatalf("origin válido: status = %d", ok.Code)
	}
}

func TestCabecalhosDeSeguranca(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/api/system", "", nil)
	for _, h := range []string{"Content-Security-Policy", "X-Content-Type-Options", "Referrer-Policy", "X-Frame-Options"} {
		if rec.Header().Get(h) == "" {
			t.Errorf("faltou %s", h)
		}
	}
	if rec.Header().Get("Cache-Control") != "no-store" {
		t.Error("API deve ter Cache-Control no-store")
	}
	if !strings.Contains(rec.Header().Get("Content-Security-Policy"), "frame-ancestors 'none'") {
		t.Error("CSP incompleta")
	}
}

func TestIndexServido(t *testing.T) {
	x := newHarness(t)
	rec := x.do("GET", "/", "", nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "<html") {
		t.Fatalf("index: %d", rec.Code)
	}
}

func TestJSONCampoDesconhecido(t *testing.T) {
	x := newHarness(t)
	rec := x.do("PUT", "/api/system/settings", `{"hourly_cost":10,"extra":1}`, nil)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestUploadNomeInvalido(t *testing.T) {
	x := newHarness(t)
	rec := upload(x, "../x")
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
}

func TestUploadValido(t *testing.T) {
	x := newHarness(t)
	rec := upload(x, "dados.csv")
	if rec.Code != 200 {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
	if _, err := os.Stat(filepath.Join(x.cfg.HandoffDir, "fake", "inbox", "dados.csv")); err != nil {
		t.Fatal(err)
	}
}

func upload(x *harness, name string) *httptest.ResponseRecorder {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	hdr := textproto.MIMEHeader{}
	hdr.Set("Content-Disposition", `form-data; name="file"; filename="`+name+`"`)
	p, _ := mw.CreatePart(hdr)
	p.Write([]byte("a,b\n1,2\n"))
	mw.Close()
	return x.do("POST", "/api/handoff/fake/upload", buf.String(), func(r *http.Request) {
		r.Header.Set("Content-Type", mw.FormDataContentType())
	})
}

func TestStartBotInexistente(t *testing.T) {
	x := newHarness(t)
	if rec := x.do("POST", "/api/bots/nao-existe/start", "", nil); rec.Code != http.StatusNotFound {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestStartStopBot(t *testing.T) {
	x := newHarness(t)
	if rec := x.do("POST", "/api/bots/fake/start", "", nil); rec.Code != 200 {
		t.Fatalf("start = %d %s", rec.Code, rec.Body)
	}
	if rec := x.do("POST", "/api/bots/fake/start", "", nil); rec.Code != http.StatusConflict {
		t.Fatalf("segundo start = %d", rec.Code)
	}
	var views []BotView
	decode(t, x.do("GET", "/api/bots", "", nil), &views)
	if len(views) != 1 || !views[0].Running || views[0].Current == nil {
		t.Fatalf("view = %+v", views)
	}
	if rec := x.do("POST", "/api/bots/fake/stop", "", nil); rec.Code != 200 {
		t.Fatalf("stop = %d", rec.Code)
	}
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		if len(x.cfgRunning()) == 0 {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if rec := x.do("POST", "/api/bots/fake/stop", "", nil); rec.Code != http.StatusConflict {
		t.Fatalf("stop parado = %d", rec.Code)
	}
}

func (x *harness) cfgRunning() []BotView {
	var views []BotView
	rec := x.do("GET", "/api/bots", "", nil)
	_ = json.Unmarshal(rec.Body.Bytes(), &views)
	var out []BotView
	for _, v := range views {
		if v.Running {
			out = append(out, v)
		}
	}
	return out
}

func decode(t *testing.T, rec *httptest.ResponseRecorder, dst any) {
	t.Helper()
	if rec.Code != 200 {
		t.Fatalf("status = %d body=%s", rec.Code, rec.Body)
	}
	if err := json.Unmarshal(rec.Body.Bytes(), dst); err != nil {
		t.Fatalf("JSON inválido: %v", err)
	}
}

func TestOverviewEBots(t *testing.T) {
	x := newHarness(t)
	var ov Overview
	decode(t, x.do("GET", "/api/overview?days=7", "", nil), &ov)
	if len(ov.Days) != 7 {
		t.Fatalf("days = %d", len(ov.Days))
	}
	var views []BotView
	decode(t, x.do("GET", "/api/bots", "", nil), &views)
	if len(views) != 1 || views[0].ID != "fake" || views[0].Path != "fake" {
		t.Fatalf("views = %+v", views)
	}
	if strings.Contains(x.do("GET", "/api/bots", "", nil).Body.String(), x.cfg.Root) {
		t.Fatal("caminho absoluto vazou")
	}
	if rec := x.do("GET", "/api/overview?days=99", "", nil); rec.Code != http.StatusBadRequest {
		t.Fatalf("days inválido = %d", rec.Code)
	}
}

func TestSettingsPersistem(t *testing.T) {
	x := newHarness(t)
	var si SystemInfo
	rec := x.do("PUT", "/api/system/settings", `{"hourly_cost":42.5}`, nil)
	decode(t, rec, &si)
	if si.HourlyCost != 42.5 {
		t.Fatalf("hourly = %v", si.HourlyCost)
	}
	reloaded, err := config.Load(x.cfg.Root)
	if err != nil || reloaded.HourlyCost != 42.5 {
		t.Fatalf("não persistiu: %v %v", reloaded.HourlyCost, err)
	}
	if rec := x.do("PUT", "/api/system/settings", `{"hourly_cost":-1}`, nil); rec.Code != http.StatusBadRequest {
		t.Fatalf("negativo = %d", rec.Code)
	}
}

func TestBotSettings(t *testing.T) {
	x := newHarness(t)
	var v BotView
	decode(t, x.do("PUT", "/api/bots/fake/settings", `{"minutes_saved":7}`, nil), &v)
	if v.MinutesSaved != 7 || v.MinutesPerItem != 2 {
		t.Fatalf("view = %+v", v)
	}
	if rec := x.do("PUT", "/api/bots/fake/settings", `{"minutes_saved":-3}`, nil); rec.Code != http.StatusBadRequest {
		t.Fatalf("status = %d", rec.Code)
	}
}

func TestChainsCRUD(t *testing.T) {
	x := newHarness(t)
	var c chains.Chain
	decode(t, x.do("POST", "/api/chains", `{"name":"A","steps":["fake"],"stop_on_error":true}`, nil), &c)
	if c.ID == "" {
		t.Fatal("sem id")
	}
	if rec := x.do("POST", "/api/chains", `{"name":"B","steps":["nada"]}`, nil); rec.Code != http.StatusBadRequest {
		t.Fatalf("passo inexistente = %d", rec.Code)
	}
	if rec := x.do("DELETE", "/api/chains/"+c.ID, "", nil); rec.Code != 200 {
		t.Fatalf("delete = %d", rec.Code)
	}
	if rec := x.do("DELETE", "/api/chains/"+c.ID, "", nil); rec.Code != 404 {
		t.Fatalf("delete 2 = %d", rec.Code)
	}
}

func TestEventosSSE(t *testing.T) {
	x := newHarness(t)
	srv := httptest.NewServer(x.h)
	defer srv.Close()
	req, _ := http.NewRequest("GET", srv.URL+"/api/events", nil)
	req.Host = "127.0.0.1:" + itoa(x.port)
	req.Header.Set("Authorization", "Bearer "+testToken)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	resp, err := http.DefaultClient.Do(req.WithContext(ctx))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if !strings.HasPrefix(resp.Header.Get("Content-Type"), "text/event-stream") {
		t.Fatalf("content-type = %q", resp.Header.Get("Content-Type"))
	}
}
