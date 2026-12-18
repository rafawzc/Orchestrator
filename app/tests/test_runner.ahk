#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\config.ahk"
#Include "%A_LineFile%\..\..\lib\core\runner.ahk"

class CapturePub {
    events := []
    Publish(kind, data) {
        this.events.Push([kind, data])
    }
    Count(kind) {
        n := 0
        for e in this.events {
            if (e[1] = kind)
                n += 1
        }
        return n
    }
}

; Ambiente de teste: raiz temporaria, Config, Store, Runner e bots falsos.
class RunnerEnv {
    __New() {
        this.root := TempDir("run")
        this.cfg := Config(this.root)
        this.cfg.DoneGraceSec := 1
        this.st := Store({ dir: this.root "\data", detailTtlSec: 86400, statsDays: 7, debounceMs: 50 })
        this.pub := CapturePub()
        this.bots := Map()
        this.runner := Runner(this.cfg, this.st, this.pub, (id) => this.bots.Has(id) ? this.bots[id] : "")
    }

    ; Cria um bot falso: body e o codigo AHK v2 do script.
    AddBot(id, body, perItem := 0, minutes := 0, timeout := 0, closeOnDone := 1) {
        dir := this.root "\bots\" id
        WriteText(dir "\bot.ahk", "#Requires AutoHotkey v2.0`n" body)
        this.bots[id] := Map("id", id, "name", "Bot " id, "path", dir, "entry", dir "\bot.ahk", "type", "ahk",
            "minutes_saved", minutes, "minutes_per_item", perItem, "timeout_seconds", timeout, "close_on_done", closeOnDone)
    }

    Run(id, waitMs := 20000) {
        this.runner.Start(id)
        WaitFor(() => !this.runner.runs.Has(id), waitMs)
        return this.st.LastExecution(id)
    }

    LogText(id) {
        txt := ""
        for l in this.st.Logs(Map("bot", id, "limit", 2000))
            txt .= l["source"] "|" l["level"] "|" l["message"] "`n"
        return txt
    }

    Close() {
        this.runner.StopAll()
        WaitFor(() => this.runner.runs.Count = 0, 6000)
        this.st.Close()
    }
}


Test("runner: sucesso com ganho medido, itens e protocolo ORCH_*", RunnerSuccess)
Test("runner: ganho estimado quando nao ha minutos por item", RunnerEstimated)
Test("runner: falha por codigo de saida gera alerta", RunnerFail)
Test("runner: ORCH_DONE falha tem precedencia sobre o codigo 0", RunnerDoneFailed)
Test("runner: timeout encerra o bot e marca timeout", RunnerTimeout)
Test("runner: ORCH_DONE fecha bot que ficou dormindo", RunnerDoneClosesSleeper)
Test("runner: stop fecha o bot e marca stopped", RunnerStop)
Test("runner: PII da saida do bot e mascarada", RunnerPii)
Test("runner: ORCH_STATE_SET mascarado e limites de ITEMS", RunnerStateAndItems)
Test("runner: variaveis ORCHESTRATOR_* chegam ao bot sem alterar o ambiente local", RunnerEnvVars)
Test("runner: acentos em UTF-8 e ANSI e linha longa truncada", RunnerEncoding)
Test("runner: erros de infraestrutura (bot desconhecido, arquivo ausente, ja rodando)", RunnerInfra)
Test("runner: protocolo ORCH_* (parse)", RunnerParse)

RunnerSuccess() {
    env := RunnerEnv()
    env.AddBot("ok", 'FileAppend("ORCH_LOG INFO ola``nORCH_ITEMS 3``nORCH_ITEMS 1``nORCH_ITEMS_FAILED 1``n", "*", "UTF-8-RAW")', 2)
    e := env.Run("ok")
    AssertEq(e["status"], "success")
    AssertEq(e["items"], 4)
    AssertEq(e["items_failed"], 1)
    AssertEq(e["minutes_saved"], 8)
    AssertEq(e["gain_kind"], "medido")
    AssertEq(e["exit_code"], 0)
    AssertTrue(e["pid"] > 0)
    day := Tempo.DayKey(Tempo.Epoch())
    stat := env.st.Stats()[day]["ok"]
    AssertEq(stat["minutes_measured"], 8)
    AssertEq(stat["runs"], 1)
    AssertContains(env.LogText("ok"), "sdk|INFO|ola")
    AssertTrue(env.pub.Count("execution") >= 2, "eventos de execucao")
    AssertTrue(env.pub.Count("progress") >= 1, "evento de progresso")
    env.Close()
}

RunnerEstimated() {
    env := RunnerEnv()
    env.AddBot("est", 'FileAppend("so texto``n", "*")', 0, 5)
    e := env.Run("est")
    AssertEq(e["status"], "success")
    AssertEq(e["minutes_saved"], 5)
    AssertEq(e["gain_kind"], "estimado")
    env.AddBot("zero", 'FileAppend("nada``n", "*")', 2, 5)
    e := env.Run("zero")
    AssertEq(e["minutes_saved"], 0, "com minutos por item e sem itens nao inventa ganho")
    env.Close()
}

RunnerFail() {
    env := RunnerEnv()
    env.AddBot("f", 'FileAppend("deu erro grave``n", "*")' "`nExitApp(3)", 0, 5)
    e := env.Run("f")
    AssertEq(e["status"], "failed")
    AssertEq(e["exit_code"], 3)
    AssertEq(e["minutes_saved"], 0)
    alerts := env.st.Alerts()
    AssertEq(alerts.Length, 1)
    AssertEq(alerts[1]["kind"], "failed")
    AssertContains(env.LogText("f"), "ERROR|deu erro grave", "linha sem prefixo com 'erro' vira ERROR")
    env.Close()
}

RunnerDoneFailed() {
    env := RunnerEnv()
    env.AddBot("df", 'FileAppend("ORCH_DONE failed falhou no passo 2``n", "*", "UTF-8-RAW")')
    e := env.Run("df")
    AssertEq(e["status"], "failed", "DONE failed vence o codigo 0")
    AssertEq(e["note"], "falhou no passo 2")
    env.Close()
}

RunnerTimeout() {
    env := RunnerEnv()
    env.AddBot("to", "Sleep(60000)", 0, 0, 1)
    e := env.Run("to", 20000)
    AssertEq(e["status"], "timeout")
    AssertContains(env.LogText("to"), "Tempo limite")
    env.Close()
}

RunnerDoneClosesSleeper() {
    env := RunnerEnv()
    env.AddBot("ds", 'FileAppend("ORCH_DONE success tudo certo``n", "*", "UTF-8-RAW")' "`nSleep(60000)")
    start := A_TickCount
    e := env.Run("ds", 20000)
    AssertEq(e["status"], "success", "DONE tem precedencia sobre o codigo de saida")
    AssertEq(e["note"], "tudo certo")
    AssertTrue(A_TickCount - start < 15000, "fechou o bot dormindo")
    env.Close()
}

RunnerStop() {
    env := RunnerEnv()
    env.AddBot("sl", "Sleep(60000)")
    env.runner.Start("sl")
    AssertTrue(env.runner.Running().Has("sl"))
    Sleep(500)
    env.runner.Stop("sl")
    AssertTrue(WaitFor(() => !env.runner.runs.Has("sl"), 15000), "terminou depois do stop")
    e := env.st.LastExecution("sl")
    AssertEq(e["status"], "stopped")
    AssertEq(env.st.Alerts().Length, 0, "parada manual nao gera alerta")
    try {
        env.runner.Stop("sl")
        AssertTrue(false, "stop sem rodar devia lancar")
    } catch as err {
        AssertEq(err.kind, "not_running")
    }
    env.Close()
}

RunnerPii() {
    env := RunnerEnv()
    env.AddBot("pii", 'FileAppend("cliente joao@x.com cpf 123.456.789-09 pagou R$ 10,00``nORCH_LOG INFO senha: abc123``nORCH_DONE ok fim para maria@x.com``n", "*", "UTF-8-RAW")')
    e := env.Run("pii")
    txt := env.LogText("pii")
    AssertContains(txt, "cliente [email] cpf [cpf] pagou R$ [valor]")
    AssertContains(txt, "senha: [segredo]")
    AssertNotContains(txt, "joao@x.com")
    AssertNotContains(txt, "123.456.789-09")
    AssertEq(e["note"], "fim para [email]", "nota do DONE mascarada")
    for ev in env.pub.events {
        if (ev[1] = "log")
            AssertNotContains(ev[2]["message"], "@x.com", "evento para a UI mascarado")
    }
    env.Close()
}

RunnerStateAndItems() {
    env := RunnerEnv()
    env.AddBot("st", "FileAppend('ORCH_STATE_SET {`"key`":`"ultimo`",`"value`":{`"senha`":`"x`",`"n`":`"ok`"}}``nORCH_STATE_SET lixo``nORCH_ITEMS -1``nORCH_ITEMS 2000000``nORCH_ITEMS abc``nORCH_ITEMS``n', '*', 'UTF-8-RAW')")
    e := env.Run("st")
    state := env.st.BotState("st")
    AssertEq(state["ultimo"]["senha"], "[segredo]")
    AssertEq(state["ultimo"]["n"], "ok")
    AssertEq(e["items"], 1, "ORCH_ITEMS sem numero vale 1; invalidos viram aviso")
    txt := env.LogText("st")
    AssertContains(txt, "ORCH_STATE_SET inválido")
    AssertContains(txt, "ORCH_ITEMS com número inválido")
    env.Close()
}

RunnerEnvVars() {
    env := RunnerEnv()
    env.AddBot("ev", 'FileAppend("bot=" EnvGet("ORCHESTRATOR_BOT_ID") " exec=" EnvGet("ORCHESTRATOR_EXECUTION_ID") " in=" EnvGet("ORCHESTRATOR_INPUT_DIR") " out=" EnvGet("ORCHESTRATOR_OUTPUT_DIR") "``n", "*", "UTF-8-RAW")')
    before := EnvGet("ORCHESTRATOR_BOT_ID")
    e := env.Run("ev")
    txt := env.LogText("ev")
    AssertContains(txt, "bot=ev exec=" e["id"])
    AssertContains(txt, "\handoff\ev\inbox")
    AssertContains(txt, "\handoff\ev\outbox")
    AssertEq(EnvGet("ORCHESTRATOR_BOT_ID"), before, "ambiente do orquestrador intacto")
    AssertTrue(DirExist(env.root "\handoff\ev\done"))
    env.Close()
}

RunnerEncoding() {
    env := RunnerEnv()
    ; ANSI (CP1252) via FileAppend padrao e UTF-8 via RAW; mais uma linha de 70 KB.
    env.AddBot("enc", 'FileAppend("ação em ANSI``n", "*", "CP1252")' "`n" 'FileAppend("ação em UTF-8 ✓``n", "*", "UTF-8-RAW")' "`n"
        . 'FileAppend(Format("{:70000}", "x") "``nfim``n", "*", "UTF-8-RAW")')
    env.Run("enc")
    txt := env.LogText("enc")
    AssertContains(txt, "ação em ANSI")
    AssertContains(txt, "ação em UTF-8 ✓")
    AssertContains(txt, "linha truncada")
    AssertContains(txt, "|fim")
    env.Close()
}

RunnerInfra() {
    env := RunnerEnv()
    try {
        env.runner.Start("nao-existe")
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "unknown")
    }
    env.AddBot("sem", "x := 1")
    FileDelete(env.bots["sem"]["entry"])
    try {
        env.runner.Start("sem")
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "infra")
        AssertContains(e.Message, "arquivo do bot não encontrado")
        AssertNotContains(e.Message, env.root, "sem caminho absoluto")
    }
    AssertEq(env.st.LastExecution("sem")["status"], "infra_error")
    AssertEq(env.st.Alerts().Length, 1)
    env.AddBot("sl2", "Sleep(60000)")
    env.runner.Start("sl2")
    try {
        env.runner.Start("sl2")
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "already")
    }
    env.runner.StopAll()
    try {
        env.runner.Start("sl2")
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "shutting")
    }
    env.Close()
}

RunnerParse() {
    m := Protocol.Parse("ORCH_DONE falha motivo x")
    AssertFalse(m["doneOk"])
    AssertEq(m["text"], "motivo x")
    m := Protocol.Parse("ORCH_DONE concluido sem status")
    AssertTrue(m["doneOk"])
    AssertEq(m["text"], "concluido sem status")
    m := Protocol.Parse('ORCH_LOG {"level":"warn","message":"oi"}')
    AssertEq(m["level"], "warn")
    AssertEq(m["text"], "oi")
    m := Protocol.Parse("ORCH_LOG sem nivel aqui")
    AssertEq(m["level"], "INFO")
    AssertEq(m["text"], "sem nivel aqui")
    AssertEq(Protocol.Parse("ORCH_ITEMS 5")["count"], 5)
    AssertEq(Protocol.Parse("ORCH_ITEMS")["count"], 1)
    AssertEq(Protocol.Parse("ORCH_ITEMS 1000001")["kind"], "text")
    AssertEq(Protocol.Parse("aviso: algo")["level"], "WARN")
    AssertEq(Protocol.Parse("ORCH_HEARTBEAT")["kind"], "heartbeat")
}
