package runner

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"orchestrator/internal/bots"
	"orchestrator/internal/config"
	"orchestrator/internal/store"
)

type nopPub struct {
	mu     sync.Mutex
	events []string
}

func (p *nopPub) Publish(kind string, _ any) {
	p.mu.Lock()
	p.events = append(p.events, kind)
	p.mu.Unlock()
}

func setup(t *testing.T, script string, mutate func(*bots.Bot)) (*Manager, *store.Store) {
	t.Helper()
	root := t.TempDir()
	cfg, _ := config.Load(root)
	cfg.DoneGraceSec = 0
	botDir := filepath.Join(root, "bots", "fake")
	os.MkdirAll(botDir, 0o755)
	os.WriteFile(filepath.Join(botDir, "run.sh"), []byte(script), 0o755)
	st, err := store.Open(store.Options{Dir: cfg.DataDir, DetailTTL: 24 * time.Hour, StatsDays: 7})
	if err != nil {
		t.Fatal(err)
	}
	b := bots.Bot{ID: "fake", Name: "Fake", Path: botDir, Type: "command", Command: []string{"sh", "run.sh"}, MinutesSaved: 10, MinutesPerItem: 2, TimeoutSec: 30, CloseOnDone: true}
	if mutate != nil {
		mutate(&b)
	}
	lookup := func(id string) (bots.Bot, bool) { return b, id == b.ID }
	return New(cfg, st, &nopPub{}, lookup), st
}

func runAndWait(t *testing.T, m *Manager, st *store.Store) store.Execution {
	t.Helper()
	e, done, err := m.Start("fake", StartOptions{})
	if err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
	case <-time.After(20 * time.Second):
		t.Fatal("bot não terminou")
	}
	final, _ := st.Execution(e.ID)
	return final
}

func TestSuccessWithMeasuredGain(t *testing.T) {
	m, st := setup(t, "echo 'ORCH_LOG INFO começando'\necho 'ORCH_ITEMS 3'\necho 'ORCH_ITEMS 2'\necho 'ORCH_ITEMS_FAILED 1'\necho 'mandei para ana@x.com'\necho \"input=$ORCHESTRATOR_INPUT_DIR\"\n", nil)
	e := runAndWait(t, m, st)
	if e.Status != store.StatusSuccess || e.Items != 5 || e.ItemsFailed != 1 {
		t.Fatalf("execução inesperada: %+v", e)
	}
	if e.MinutesSaved != 10 || e.GainKind != store.GainMeasured {
		t.Fatalf("ganho esperado 5 itens x 2 min = 10 medido, veio %v %s", e.MinutesSaved, e.GainKind)
	}
	logs := st.Logs(store.LogQuery{ExecID: e.ID, Text: "mandei"})
	if len(logs) != 1 || logs[0].Msg != "mandei para [email]" {
		t.Fatalf("log não mascarado: %+v", logs)
	}
	if len(st.Logs(store.LogQuery{ExecID: e.ID, Text: "handoff"})) != 1 {
		t.Fatal("bot deveria receber ORCHESTRATOR_INPUT_DIR")
	}
}

func TestFailureRaisesAlertAndNoGain(t *testing.T) {
	m, st := setup(t, "echo erro grave\nexit 3\n", nil)
	e := runAndWait(t, m, st)
	if e.Status != store.StatusFailed || *e.ExitCode != 3 || e.MinutesSaved != 0 {
		t.Fatalf("execução inesperada: %+v", e)
	}
	if len(st.Alerts()) != 1 {
		t.Fatal("falha deveria gerar alerta")
	}
}

func TestEstimatedGainWithoutItems(t *testing.T) {
	m, st := setup(t, "exit 0\n", func(b *bots.Bot) { b.MinutesPerItem = 0 })
	e := runAndWait(t, m, st)
	if e.MinutesSaved != 10 || e.GainKind != store.GainEstimated {
		t.Fatalf("ganho estimado esperado, veio %+v", e)
	}
}

func TestDoneSignalClosesInteractiveBot(t *testing.T) {
	m, st := setup(t, "echo 'ORCH_ITEMS 4'\necho 'ORCH_DONE success tudo certo'\nsleep 30\n", nil)
	start := time.Now()
	e := runAndWait(t, m, st)
	if e.Status != store.StatusSuccess || e.Note != "tudo certo" {
		t.Fatalf("ORCH_DONE deveria encerrar com sucesso: %+v", e)
	}
	if time.Since(start) > 15*time.Second {
		t.Fatal("ORCH_DONE não fechou o bot")
	}
}

func TestTimeout(t *testing.T) {
	m, st := setup(t, "sleep 30\n", func(b *bots.Bot) { b.TimeoutSec = 1 })
	e, done, err := m.Start("fake", StartOptions{})
	if err != nil {
		t.Fatal(err)
	}
	time.Sleep(1200 * time.Millisecond)
	m.Watch()
	<-done
	final, _ := st.Execution(e.ID)
	if final.Status != store.StatusTimeout {
		t.Fatalf("esperava timeout, veio %s", final.Status)
	}
}

func TestStopAndAlreadyRunning(t *testing.T) {
	m, st := setup(t, "sleep 30\n", nil)
	e, done, err := m.Start("fake", StartOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := m.Start("fake", StartOptions{}); err != ErrAlreadyRunning {
		t.Fatalf("esperava ErrAlreadyRunning, veio %v", err)
	}
	if err := m.Stop("fake"); err != nil {
		t.Fatal(err)
	}
	<-done
	final, _ := st.Execution(e.ID)
	if final.Status != store.StatusStopped {
		t.Fatalf("esperava stopped, veio %s", final.Status)
	}
	if len(m.Running()) != 0 {
		t.Fatal("não deveria restar bot rodando")
	}
}

func TestParseAndDecode(t *testing.T) {
	if msg := parse("ORCH_DONE failed deu ruim"); msg.kind != kindDone || msg.doneOK || msg.text != "deu ruim" {
		t.Errorf("ORCH_DONE failed: %+v", msg)
	}
	if msg := parse("ORCH_DONE"); !msg.doneOK {
		t.Errorf("ORCH_DONE sem status deve ser sucesso")
	}
	if msg := parse(`ORCH_LOG {"level":"WARN","message":"x"}`); msg.level != "WARN" || msg.text != "x" {
		t.Errorf("ORCH_LOG json: %+v", msg)
	}
	if got := decode([]byte{'a', 0xE7, 0xE3, 'o', 0x80}); got != "açãoxx"[:0]+"a\u00e7\u00e3o€" {
		t.Errorf("decode cp1252 = %q", got)
	}
}

func TestGainTable(t *testing.T) {
	cases := []struct {
		name string
		bot  bots.Bot
		exec store.Execution
		want float64
		kind string
	}{
		{"medido com itens", bots.Bot{MinutesPerItem: 2, MinutesSaved: 10}, store.Execution{Items: 5, Status: store.StatusSuccess}, 10, store.GainMeasured},
		{"medido sem itens não cai no estimado", bots.Bot{MinutesPerItem: 2, MinutesSaved: 10}, store.Execution{Status: store.StatusSuccess}, 0, ""},
		{"medido conta itens mesmo com falha", bots.Bot{MinutesPerItem: 1.5}, store.Execution{Items: 4, Status: store.StatusFailed}, 6, store.GainMeasured},
		{"estimado em sucesso", bots.Bot{MinutesSaved: 10}, store.Execution{Status: store.StatusSuccess}, 10, store.GainEstimated},
		{"estimado ignora itens", bots.Bot{MinutesSaved: 10}, store.Execution{Items: 9, Status: store.StatusSuccess}, 10, store.GainEstimated},
		{"estimado não conta falha", bots.Bot{MinutesSaved: 10}, store.Execution{Status: store.StatusFailed}, 0, ""},
		{"sem configuração", bots.Bot{}, store.Execution{Items: 3, Status: store.StatusSuccess}, 0, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, kind := Gain(c.bot, c.exec)
			if got != c.want || kind != c.kind {
				t.Fatalf("Gain = %v %q, esperado %v %q", got, kind, c.want, c.kind)
			}
		})
	}
}

func TestParseDoneTable(t *testing.T) {
	cases := []struct {
		rest string
		ok   bool
		text string
	}{
		{"", true, ""},
		{"success", true, ""},
		{"success tudo certo", true, "tudo certo"},
		{"OK feito", true, "feito"},
		{"failed deu ruim", false, "deu ruim"},
		{"FALHA", false, ""},
		{"erro x y", false, "x y"},
		{"mensagem sem status", true, "mensagem sem status"},
	}
	for _, c := range cases {
		t.Run(c.rest, func(t *testing.T) {
			m := parse(strings.TrimSpace("ORCH_DONE " + c.rest))
			if m.kind != kindDone || m.doneOK != c.ok || m.text != c.text {
				t.Fatalf("parse = %+v", m)
			}
			if d := parseDone(c.rest); d.doneOK != c.ok || d.text != c.text {
				t.Fatalf("parseDone = %+v", d)
			}
		})
	}
}

func TestParseItemsLimits(t *testing.T) {
	cases := []struct {
		line string
		kind msgKind
		n    int64
	}{
		{"ORCH_ITEMS", kindItems, 1},
		{"ORCH_ITEMS 7", kindItems, 7},
		{"ORCH_ITEMS 1000000", kindItems, 1000000},
		{"ORCH_ITEMS 1000001", kindText, 0},
		{"ORCH_ITEMS -1", kindText, 0},
		{"ORCH_ITEMS abc", kindText, 0},
		{"ORCH_ITEMS 99999999999999999999", kindText, 0},
		{"ORCH_ITEMS_FAILED 2", kindItemsFailed, 2},
		{"ORCH_ITEMS_FAILED 5000000", kindText, 0},
	}
	for _, c := range cases {
		t.Run(c.line, func(t *testing.T) {
			m := parse(c.line)
			if m.kind != c.kind || m.count != c.n {
				t.Fatalf("parse = %+v", m)
			}
		})
	}
}

func TestReadLinesKeepsWholeLine(t *testing.T) {
	long := strings.Repeat("x", maxLineBytes*3)
	input := "curta\nORCH_ITEMS 2\n" + long + "\nORCH_ITEMS 3\r\nsem quebra final"
	var got []string
	readLines(strings.NewReader(input), func(s string) { got = append(got, s) })
	if len(got) != 5 {
		t.Fatalf("linhas = %d: %q", len(got), got)
	}
	if got[1] != "ORCH_ITEMS 2" || got[3] != "ORCH_ITEMS 3" || got[4] != "sem quebra final" {
		t.Fatalf("linhas ORCH_* foram mascaradas: %q", got)
	}
	if len(got[2]) > maxLineBytes+64 || !strings.HasPrefix(got[2], "xxxx") {
		t.Fatalf("linha longa deveria ser truncada (len=%d)", len(got[2]))
	}
}

func TestReadLinesDecodesAnsi(t *testing.T) {
	var got []string
	readLines(bytes.NewReader([]byte{'a', 0xE7, 0xE3, 'o', '\n'}), func(s string) { got = append(got, s) })
	if len(got) != 1 || got[0] != "a\u00e7\u00e3o" {
		t.Fatalf("got %q", got)
	}
}

func TestFindAHKOrder(t *testing.T) {
	root := t.TempDir()
	cfg, _ := config.Load(root)
	ahkDir := filepath.Join(cfg.ToolsDir, "ahk")
	os.MkdirAll(ahkDir, 0o755)
	installed := filepath.Join(root, "install", "AutoHotkey64.exe")
	os.MkdirAll(filepath.Dir(installed), 0o755)
	os.WriteFile(installed, nil, 0o755)
	cfg.AHKPaths = []string{filepath.Join(root, "nada.exe"), installed}
	m := New(cfg, nil, &nopPub{}, nil)
	t.Setenv("PATH", t.TempDir())

	if m.findAHK() != installed {
		t.Fatalf("sem nada em tools deveria usar a instalação: %q", m.findAHK())
	}
	ux := filepath.Join(ahkDir, "AutoHotkeyUX.exe")
	os.WriteFile(ux, nil, 0o755)
	if m.findAHK() != installed {
		t.Fatalf("instalação v2 deve vir antes do UX: %q", m.findAHK())
	}
	portable := filepath.Join(ahkDir, "AutoHotkey32.exe")
	os.WriteFile(portable, nil, 0o755)
	if m.findAHK() != portable {
		t.Fatalf("portátil deve vir antes da instalação: %q", m.findAHK())
	}
	os.Remove(portable)
	os.Remove(installed)
	if m.findAHK() != ux {
		t.Fatalf("UX é o último recurso local: %q", m.findAHK())
	}
	os.Remove(ux)
	if m.findAHK() != "" {
		t.Fatalf("nada encontrado deveria devolver vazio: %q", m.findAHK())
	}
}

func TestFailToStartRecordsEndAndHidesPaths(t *testing.T) {
	m, st := setup(t, "", func(b *bots.Bot) { b.Command = []string{"/caminho/absoluto/que/nao/existe/bin"} })
	e, done, err := m.Start("fake", StartOptions{})
	if err == nil {
		t.Fatal("deveria falhar")
	}
	<-done
	var infra *InfraError
	if !errors.As(err, &infra) {
		t.Fatalf("erro deveria ser InfraError: %T", err)
	}
	if strings.Contains(err.Error(), "/caminho") || strings.Contains(e.Note, "/caminho") {
		t.Fatalf("caminho absoluto vazou: %q / %q", err, e.Note)
	}
	final, _ := st.Execution(e.ID)
	if final.Status != store.StatusInfraError || final.EndedAt == nil {
		t.Fatalf("execução deveria ter fim: %+v", final)
	}
	if len(m.Running()) != 0 {
		t.Fatal("não deveria ficar rodando")
	}
}

func TestStopRequestedDuringStartup(t *testing.T) {
	m, st := setup(t, "sleep 30\n", nil)
	bot, _ := m.lookup("fake")
	r := &run{bot: bot, done: make(chan struct{}), stopReq: true}
	r.exec = st.StartExecution(store.Execution{BotID: "fake", BotName: "Fake", Trigger: "manual"})
	m.mu.Lock()
	m.running["fake"] = r
	m.mu.Unlock()
	if _, err := m.spawn(r, StartOptions{}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-r.done:
	case <-time.After(15 * time.Second):
		t.Fatal("parada pedida durante a subida foi ignorada")
	}
	final, _ := st.Execution(r.exec.ID)
	if final.Status != store.StatusStopped {
		t.Fatalf("esperava stopped, veio %s", final.Status)
	}
}

func TestLogLimitKeepsProcessingProtocol(t *testing.T) {
	script := "i=0\nwhile [ $i -lt 40 ]; do echo \"linha $i\"; i=$((i+1)); done\necho 'ORCH_ITEMS 3'\n"
	m, st := setup(t, script, nil)
	m.maxLogs = 10
	e := runAndWait(t, m, st)
	if e.Items != 3 {
		t.Fatalf("ORCH_ITEMS deve continuar valendo após o limite: %+v", e)
	}
	if n := len(st.Logs(store.LogQuery{ExecID: e.ID, Text: "linha"})); n != 10 {
		t.Fatalf("logs do bot = %d, esperado 10", n)
	}
	if len(st.Logs(store.LogQuery{ExecID: e.ID, Text: "limite de logs atingido"})) != 1 {
		t.Fatal("deveria avisar uma vez que o limite foi atingido")
	}
}

func TestItemsTotalIsCapped(t *testing.T) {
	var sb strings.Builder
	for i := 0; i < 12; i++ {
		sb.WriteString("echo 'ORCH_ITEMS 1000000'\n")
	}
	m, st := setup(t, sb.String(), nil)
	e := runAndWait(t, m, st)
	if e.Items != maxItemsPerRun {
		t.Fatalf("items = %d, esperado teto %d", e.Items, maxItemsPerRun)
	}
}

func TestTimeoutZeroMeansNoLimit(t *testing.T) {
	m, st := setup(t, "sleep 30\n", func(b *bots.Bot) { b.TimeoutSec = 0 })
	var offset atomic.Int64
	m.now = func() time.Time { return time.Now().Add(time.Duration(offset.Load())) }
	e, done, err := m.Start("fake", StartOptions{})
	if err != nil {
		t.Fatal(err)
	}
	offset.Store(int64(100 * time.Hour))
	m.Watch()
	time.Sleep(300 * time.Millisecond)
	select {
	case <-done:
		t.Fatal("timeout 0 não deveria encerrar o bot")
	default:
	}
	_ = m.Stop("fake")
	<-done
	if final, _ := st.Execution(e.ID); final.Status == store.StatusTimeout {
		t.Fatal("não deveria ser timeout")
	}
}

func TestStartAfterStopAllIsRefused(t *testing.T) {
	m, _ := setup(t, "exit 0\n", nil)
	m.StopAll()
	if _, _, err := m.Start("fake", StartOptions{}); !errors.Is(err, ErrShuttingDown) {
		t.Fatalf("esperava ErrShuttingDown, veio %v", err)
	}
}
