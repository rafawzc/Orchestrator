#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\store.ahk"

; Relogio injetavel: StoreClock.T e o epoch atual.
class StoreClock {
    static T := 1800000000  ; 2027-01-15, fixo
    static Now() => StoreClock.T
}

NewStore(dir, ttl := 86400, days := 7, maxLogs := 20000) {
    StoreClock.T := 1800000000
    return Store({ dir: dir, detailTtlSec: ttl, statsDays: days, now: () => StoreClock.Now(), debounceMs: 50, maxLogs: maxLogs })
}

NewExec(bot := "b1") => Map("bot_id", bot, "bot_name", "Bot Um", "trigger", "manual")

Test("store: ids de log e de execucao sao contadores separados", StoreIds)
Test("store: mascara Note, Title, Detail e logs", StoreMasking)
Test("store: execucao running vira interrupted e entra nas estatisticas", StoreInterrupted)
Test("store: retencao de 24 h para detalhes e 7 dias para resumos (relogio injetado)", StoreRetention)
Test("store: limite de logs em memoria", StoreMaxLogs)
Test("store: gravacao atomica e adiada (debounce) e logs JSONL por hora", StoreDebounce)
Test("store: estado dos bots mascarado, com limites", StoreBotState)
Test("store: contadores persistem entre aberturas e arquivo corrompido e preservado", StoreReopen)
Test("store: consulta de logs e execucoes", StoreQueries)
Test("store: alertas e ack", StoreAlerts)

StoreIds() {
    dir := TempDir("ids")
    s := NewStore(dir)
    e1 := s.StartExecution(NewExec())
    logs := s.AddLogs([Map("bot_id", "b1", "execution_id", e1["id"], "level", "info", "message", "a")])
    e2 := s.StartExecution(NewExec())
    AssertEq(e1["id"], 1)
    AssertEq(e2["id"], 2, "ids de execucao sequenciais")
    AssertEq(logs[1]["id"], 1, "contador de logs e proprio")
    AssertEq(s.AddLogs([Map("bot_id", "b1", "message", "b")])[1]["id"], 2)
    AssertEq(e1["status"], "running")
    s.Close()
}

StoreMasking() {
    s := NewStore(TempDir("mask"))
    e := NewExec()
    e["note"] := "cliente joao@x.com cpf 123.456.789-09"
    e := s.StartExecution(e)
    AssertEq(e["note"], "cliente [email] cpf [cpf]")
    e["note"] := "senha: abc"
    e["status"] := "failed"
    s.FinishExecution(e)
    AssertEq(s.Execution(e["id"])["note"], "senha: [segredo]", "Note mascarada ao finalizar")
    a := s.RaiseAlert(Map("bot_id", "b1", "kind", "x", "title", "falha com 12345678909", "detail", "token abc em joao@x.com"))
    AssertEq(a["title"], "falha com [cpf]")
    AssertEq(a["detail"], "token [segredo] em [email]")
    logs := s.AddLogs([Map("bot_id", "b1", "level", "ERRO", "message", "pagou R$ 10,00")])
    AssertEq(logs[1]["message"], "pagou R$ [valor]")
    AssertEq(logs[1]["level"], "ERROR")
    s.UpdateExecution(e["id"], (x) => x["note"] := "mail a@b.co")
    AssertEq(s.Execution(e["id"])["note"], "mail [email]", "Note mascarada no update")
    s.SaveChainRun(Map("id", "r1", "chain_id", "c1", "chain_name", "n", "status", "failed", "started_at", s.NowIso(), "steps", [], "error", "falha cpf 12345678909"))
    AssertEq(s.ChainRuns()[1]["error"], "falha cpf [cpf]")
    s.Close()
}

StoreInterrupted() {
    dir := TempDir("intr")
    s := NewStore(dir)
    e := s.StartExecution(NewExec())
    s.Flush()
    s.Close()
    s2 := NewStore(dir)
    got := s2.Execution(e["id"])
    AssertEq(got["status"], "interrupted")
    AssertContains(got["note"], "fechado durante a execução")
    day := Tempo.DayKey(StoreClock.T)
    AssertEq(s2.Stats()[day]["b1"]["interrupted"], 1, "entra nas estatisticas")
    AssertEq(s2.Stats()[day]["b1"]["runs"], 1)
    AssertEq(s2.StartExecution(NewExec())["id"], e["id"] + 1, "contador continua")
    s2.Close()
}

StoreRetention() {
    s := NewStore(TempDir("ret"))
    day0 := Tempo.DayKey(StoreClock.T)
    old := s.StartExecution(NewExec())
    old["status"] := "success"
    s.FinishExecution(old)
    s.AddLogs([Map("bot_id", "b1", "message", "antigo")])
    s.RaiseAlert(Map("bot_id", "b1", "kind", "k", "title", "t", "detail", "d"))
    s.SetBotState("b1", "k", "v")
    StoreClock.T += 23 * 3600
    s.AddLogs([Map("bot_id", "b1", "message", "recente")])
    s.Prune()
    AssertEq(s.Logs().Length, 2, "23 h depois ainda guarda tudo")
    AssertEq(s.Executions().Length, 1)
    StoreClock.T += 2 * 3600  ; 25 h depois do primeiro
    s.Prune()
    AssertEq(s.Logs().Length, 1, "log de 25 h some")
    AssertEq(s.Logs()[1]["message"], "recente")
    AssertEq(s.Executions().Length, 0, "execucao de 25 h some")
    AssertEq(s.Alerts().Length, 0)
    AssertEq(s.BotState("b1").Count, 0, "estado expira em 24 h")
    AssertTrue(s.Stats().Has(day0), "resumo diario continua")
    StoreClock.T += 5 * 86400  ; 6 dias e 1 h depois
    s.Prune()
    AssertTrue(s.Stats().Has(day0), "resumo ainda no 6o dia")
    StoreClock.T += 2 * 86400
    s.Prune()
    AssertFalse(s.Stats().Has(day0), "resumo some depois de 7 dias")
    s.Close()
}

StoreMaxLogs() {
    s := NewStore(TempDir("max"), 86400, 7, 100)
    loop 150
        s.AddLogs([Map("bot_id", "b1", "message", "l" A_Index)])
    AssertTrue(s.logList.Length <= 110, "corta em bloco acima de 110%: " s.logList.Length)
    loop 100
        s.AddLogs([Map("bot_id", "b1", "message", "m" A_Index)])
    all := s.Logs(Map("limit", 2000))
    AssertTrue(all.Length <= 110 && all.Length >= 100, "mantem cerca do limite: " all.Length)
    AssertEq(all[all.Length]["message"], "m100", "o mais novo fica")
    s.Close()
}

StoreDebounce() {
    dir := TempDir("deb")
    s := NewStore(dir)
    s.AddLogs([Map("bot_id", "b1", "message", "linha um")])
    s.StartExecution(NewExec())
    AssertFalse(FileExist(dir "\executions.json") && InStr(FileRead(dir "\executions.json"), "b1"), "ainda nao gravou (debounce)")
    ok := WaitFor(() => FileExist(dir "\executions.json") && InStr(FileRead(dir "\executions.json"), "b1"), 3000)
    AssertTrue(ok, "gravou depois do debounce")
    AssertFalse(FileExist(dir "\executions.json.tmp"), "nao sobra .tmp")
    hour := Tempo.HourKey(StoreClock.T)
    AssertTrue(FileExist(dir "\logs\" hour ".jsonl"), "log por hora")
    AssertContains(FileRead(dir "\logs\" hour ".jsonl", "UTF-8"), "linha um")
    AssertTrue(FileExist(dir "\meta.json"))
    AssertEq(s.PersistError(), "")
    s.Close()
}

StoreBotState() {
    s := NewStore(TempDir("state"))
    AssertEq(s.SetBotState("b1", "lote", Map("senha", "x", "ok", "joao@x.com", "n", 12345678901)), "")
    st := s.BotState("b1")["lote"]
    AssertEq(st["senha"], "[segredo]")
    AssertEq(st["ok"], "[email]")
    AssertEq(st["n"], "[cpf]", "11 digitos cai na regra do CPF, como no Go")
    AssertEq(s.SetBotState("b1", "k", "x", 5000), "estado: valor acima de 4 KB")
    loop 49
        s.SetBotState("b1", "k" A_Index, "v")
    AssertEq(s.SetBotState("b1", "novo", "v"), "estado: limite de 50 chaves por bot")
    AssertEq(s.SetBotState("b1", "k1", "v2"), "", "chave existente pode ser atualizada")
    s.Close()
}

StoreReopen() {
    dir := TempDir("reopen")
    s := NewStore(dir)
    s.AddLogs([Map("bot_id", "b1", "message", "x")])
    s.AddLogs([Map("bot_id", "b1", "message", "y")])
    s.Close()
    s2 := NewStore(dir)
    AssertEq(s2.AddLogs([Map("bot_id", "b1", "message", "z")])[1]["id"], 3, "id de log continua")
    AssertEq(s2.Logs().Length, 3, "logs carregados do JSONL")
    s2.Close()
    WriteText(dir "\alerts.json", "{ isto nao e json")
    s3 := Store({ dir: dir, detailTtlSec: 86400, statsDays: 7, debounceMs: 50 })  ; relogio real: o .corrompido e recente
    AssertEq(s3.Alerts().Length, 0)
    AssertTrue(FileExist(dir "\alerts.json.corrompido"), "corrompido preservado")
    s3.Close()
}

StoreQueries() {
    s := NewStore(TempDir("q"))
    e := s.StartExecution(NewExec("a"))
    s.StartExecution(NewExec("b"))
    s.AddLogs([Map("bot_id", "a", "execution_id", e["id"], "level", "info", "message", "Alpha"),
        Map("bot_id", "b", "level", "warn", "message", "Beta"),
        Map("bot_id", "a", "level", "error", "message", "Gama")])
    AssertEq(s.Logs(Map("bot", "a")).Length, 2)
    AssertEq(s.Logs(Map("level", "warn"))[1]["message"], "Beta")
    AssertEq(s.Logs(Map("q", "gam")).Length, 1)
    AssertEq(s.Logs(Map("since", 2)).Length, 1)
    AssertEq(s.Logs(Map("execution", e["id"])).Length, 1)
    AssertEq(s.Logs(Map("limit", 2))[1]["message"], "Beta", "limite pega os mais novos, em ordem cronologica")
    AssertEq(s.Executions()[1]["bot_id"], "b", "mais recentes primeiro")
    AssertEq(s.Executions("a").Length, 1)
    AssertEq(s.LastExecution("a")["id"], e["id"])
    s.Close()
}

StoreAlerts() {
    s := NewStore(TempDir("al"))
    a1 := s.RaiseAlert(Map("bot_id", "b", "kind", "k", "title", "t1", "detail", "d"))
    s.RaiseAlert(Map("bot_id", "b", "kind", "k", "title", "t2", "detail", "d"))
    AssertTrue(a1["acked"] == JSON.false)
    AssertEq(s.Alerts()[1]["title"], "t2", "mais recentes primeiro")
    s.AckAlert(a1["id"])
    AssertTrue(s.Alerts()[2]["acked"] == JSON.true)
    AssertTrue(s.Alerts()[1]["acked"] == JSON.false)
    s.AckAlert(0)
    AssertTrue(s.Alerts()[1]["acked"] == JSON.true)
    s.Close()
}
