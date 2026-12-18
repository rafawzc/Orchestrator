#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\test_runner.ahk"
#Include "%A_LineFile%\..\test_store.ahk"
#Include "%A_LineFile%\..\test_router.ahk"
#Include "%A_LineFile%\..\test_bridge.ahk"
#Include "%A_LineFile%\..\..\lib\core\applog.ahk"
#Include "%A_LineFile%\..\..\lib\core\proc.ahk"

; Rodada de correcoes: isolamento de erros, quoting, validacao de dados, bridge, logs, handoff, config.

Test("proc: Quote segue a regra do CommandLineToArgvW", HardQuote)
Test("runner: Finish sempre limpa a execucao e chama onFinish mesmo se a publicacao falhar", HardFinishFinally)
Test("runner: saida do bot e drenada por inteiro antes de finalizar", HardDrain)
Test("store: JSON valido com formato errado nao derruba a abertura", HardStoreShapes)
Test("store: falha ao serializar logs devolve o lote para a fila", HardDumpRequeue)
Test("config: retencoes limitadas e config_warning", HardConfigClamp)
Test("bridge: JSON invalido com id recebe 400 e mensagem enorme e rejeitada", HardBridgeReject)
Test("bridge: so aceita a origem https://orchestrator.app", HardBridgeOrigin)
Test("applog: arquivo por dia, mascarado, e limpeza de 24 h", HardAppLog)
Test("handoff: listagem traz display mascarado e name real", HardHandoffDisplay)

HardQuote() {
    AssertEq(Proc.Quote("abc"), "abc")
    AssertEq(Proc.Quote("a b"), '"a b"')
    AssertEq(Proc.Quote(""), '""')
    AssertEq(Proc.Quote('a"b'), '"a\"b"')
    AssertEq(Proc.Quote("C:\a b\"), '"C:\a b\\"', "barra antes da aspa final e dobrada")
    AssertEq(Proc.Quote('a\"b c'), '"a\\\"b c"', "barra antes de aspa: dobra e escapa")
    AssertEq(Proc.Quote("C:\x y\z"), '"C:\x y\z"', "barras comuns ficam")
}

class ThrowPub extends CapturePub {
    Publish(kind, data) {
        if (kind = "execution" && data["status"] != "running")
            throw Error("publicador quebrado")
        super.Publish(kind, data)
    }
}

HardFinishFinally() {
    env := RunnerEnv()
    env.pub := ThrowPub()
    env.runner.pub := env.pub
    env.AddBot("f1", "FileAppend('ORCH_LOG|info|oi``n', '*')`nExitApp(0)")
    got := []
    env.runner.Start("f1", { onFinish: (e) => got.Push(e) })
    AssertTrue(WaitFor(() => !env.runner.runs.Has("f1"), 20000), "execucao removida de runs")
    AssertEq(got.Length, 1, "onFinish chamado")
    AssertEq(env.st.LastExecution("f1")["status"], "success", "execucao gravada antes da falha")
    env.Close()
}

HardDrain() {
    env := RunnerEnv()
    ; 2000 linhas de ~100 bytes (acima do limite por ciclo) seguidas de saida imediata
    env.AddBot("d1", "loop 2000`n    FileAppend('ORCH_LOG|info|linha ' A_Index ' ' 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx``n', '*')`nExitApp(0)")
    env.Run("d1", 30000)
    AssertContains(env.LogText("d1"), "linha 2000 ", "a ultima linha chegou")
    env.Close()
}

HardStoreShapes() {
    dir := TempDir("shape")
    WriteText(dir "\executions.json", '[1, "x", {"id":"a"}, {"id":5,"bot_id":"b","status":"running","started_at":"2027-01-15T10:00:00Z"}, []]')
    WriteText(dir "\alerts.json", '[{"id":1}, 7, {"id":2,"ts":"2027-01-15T10:00:00Z","bot_id":"b","kind":"k","title":"t","detail":"d","acked":0}]')
    WriteText(dir "\stats.json", '{"2027-01-15":{"b":{"runs":"x"}, "c": 5}, "ruim": 3, "2027-01-14": []}')
    WriteText(dir "\chain_runs.json", '[{"id":"r1"}, null, 4]')
    WriteText(dir "\bot_state.json", '{"b": 5, "c": {"k": 1, "j": {"value": "v", "updated_at": "2027-01-15T10:00:00Z"}}}')
    WriteText(dir "\meta.json", '{"next_id": "abc", "next_log_id": []}')
    s := Store({ dir: dir, detailTtlSec: 86400, statsDays: 7, debounceMs: 50 })
    AssertEq(s.Executions().Length, 1, "so a execucao valida")
    AssertEq(s.Execution(5)["status"], "interrupted")
    AssertEq(s.Alerts().Length, 1, "so o alerta valido")
    AssertEq(s.AddLogs([Map("bot_id", "b", "message", "x")])[1]["id"], 1, "meta invalido volta ao padrao")
    s.Close()
}

HardDumpRequeue() {
    dir := TempDir("dump")
    s := NewStore(dir)
    s.io.dump := (v) => ThrowOnce(v)
    s.AddLogs([Map("bot_id", "b1", "message", "a")])
    err := s.Flush()
    AssertTrue(err != "", "erro informado")
    AssertEq(s.pending.Length, 1, "lote voltou para a fila")
    s.io.dump := (v) => Jsn.Dump(v)
    AssertEq(s.Flush(), "", "segunda tentativa grava")
    AssertEq(s.pending.Length, 0)
    s.Close()
    s2 := NewStore(dir)
    AssertEq(s2.Logs().Length, 1, "log chegou ao disco")
    s2.Close()
}

ThrowOnce(v) {
    throw Error("falha de proposito")
}

HardConfigClamp() {
    root := TempDir("cfg")
    WriteText(root "\config\orchestrator.json", '{"retencao_detalhes_horas": 500, "retencao_resumo_dias": 30, "retencao_inbox_dias": 90}')
    cfg := Config.Load(root)
    AssertEq(cfg.DetailRetentionHours, 24)
    AssertEq(cfg.AggregateRetentionDays, 7)
    AssertEq(cfg.InboxRetentionDays, 7)
    AssertContains(cfg.Warning, "retencao_detalhes_horas")
    AssertContains(cfg.Warning, "retencao_inbox_dias")
    root2 := TempDir("cfg2")
    WriteText(root2 "\config\orchestrator.json", '{"retencao_detalhes_horas": 0, "retencao_resumo_dias": 3}')
    cfg2 := Config.Load(root2)
    AssertEq(cfg2.DetailRetentionHours, 1, "minimo 1 h")
    AssertEq(cfg2.AggregateRetentionDays, 3, "dentro da faixa fica")
    root3 := TempDir("cfg3")
    AssertEq(Config.Load(root3).Warning, "", "padroes sem aviso")
}

HardBridgeReject() {
    env := BridgeEnv()
    env.bridge.OnRaw('{"id": 42, "kind": "req", "method": "GET", broken')
    AssertEq(env.sent.Length, 1)
    AssertEq(env.sent[1]["id"], 42)
    AssertEq(env.sent[1]["status"], 400)
    big := '{"kind":"req","id":43,"method":"POST","path":"/x","body":"'
    chunk := ""
    loop 1024
        chunk .= "0123456789abcdef"
    loop 1025
        big .= chunk
    big .= '"}'
    AssertTrue(StrLen(big) > Bridge.MaxMessageChars)
    env.bridge.OnRaw(big)
    AssertEq(env.sent.Length, 2)
    AssertEq(env.sent[2]["id"], 43)
    AssertEq(env.sent[2]["status"], 400)
    env.Close()
}

HardBridgeOrigin() {
    AssertTrue(Bridge.TrustedSource("https://orchestrator.app/index.html"))
    AssertFalse(Bridge.TrustedSource("https://orchestrator.app.evil.com/"))
    AssertFalse(Bridge.TrustedSource("https://evil.com/https://orchestrator.app/"))
    AssertFalse(Bridge.TrustedSource("http://orchestrator.app/"))
    AssertTrue(Bridge.TrustedNavigation("https://orchestrator.app"))
    AssertFalse(Bridge.TrustedNavigation("https://example.com/"))
    AssertFalse(Bridge.TrustedNavigation("file:///C:/x"))
}

HardAppLog() {
    dir := TempDir("alog")
    now := Tempo.Epoch()
    AppLog.Append(dir, "contato joao@x.com", now)
    path := AppLog.Path(dir, now)
    AssertTrue(RegExMatch(path, "orchestrator-\d{8}\.log$"), "nome com data")
    txt := Fs.ReadText(path)
    AssertContains(txt, "[email]")
    AssertNotContains(txt, "joao@x.com")
    old := dir "\orchestrator-20200101.log"
    WriteText(old, "velho")
    FileSetTime(DateAdd(A_Now, -3, "D"), old, "M")
    WriteText(dir "\orchestrator.log", "legado")
    AssertEq(AppLog.Prune(dir, now), 2, "apaga o antigo e o legado")
    AssertFalse(FileExist(old))
    AssertTrue(FileExist(path), "o de hoje fica")
}

HardHandoffDisplay() {
    dir := TempDir("hd")
    WriteText(dir "\joao@x.com.txt", "a")
    WriteText(dir "\normal.txt", "b")
    items := Handoff.List(dir)
    AssertEq(items.Length, 2)
    for it in items {
        if (it["name"] = "joao@x.com.txt") {
            AssertEq(it["display"], "[email]")
            found := true
        } else
            AssertEq(it["display"], "normal.txt")
    }
    AssertTrue(IsSet(found), "nome real preservado para o move")
}
