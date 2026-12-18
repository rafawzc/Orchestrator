#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_bridge.ahk"
#Include "%A_LineFile%\..\..\lib\core\command_check.ahk"
; Passo 2 do painel: canal stdin dos bots de protocolo 2 e POST /api/bots/{id}/commands.
; Os bots de teste ficam em tests\fixtures (echo_bot.ahk le o stdin e responde ORCH_ACK).

Test("comandos: lista branca, args e campos (CommandCheck)", CommandCheckUnit)
Test("comandos: bot eco recebe config e acao e responde ACK (200) com validacoes 404/409/422/413", CommandsEndToEnd)
Test("comandos: bot parado ou sem painel responde 409/404", CommandsNotRunning)
Test("comandos: sem ACK vira 504 e recusa do bot vira 422", CommandsAckTimeoutAndRefusal)
Test("comandos: bot que nao le o stdin nao trava o host e a fila enche (503)", CommandsQueueFull)
Test("comandos: escrita parcial e concluida pelo Pump", CommandsPartialDrain)
Test("comandos: parar envia shutdown e so forca depois da espera", CommandsShutdown)
Test("comandos: panelSend entrega ao stdin e protocolo 1 nao tem canal", CommandsPanelSendAndProtocol1)
Test("comandos: uma acao pendente por bot, 504 tira da fila o que nao saiu e ids de outra execucao nao valem", CommandsPendingAndCancel)
Test("comandos: nomes e datas com quebra de linha final, campo desconhecido longo e sufixo em maiusculas", CommandsStrictInput)
Test("comandos: bridge recusa comando enorme antes de analisar e protocolo 1 recebe stdin NUL", CommandsBridgeAndNul)
Test("comandos: dado do comando nao vai para logs e o comando zera a ociosidade", CommandsPrivacyAndTouch)

CmdBotJson() => '{"id":"eco","name":"Eco","entry":"bot.ahk","type":"ahk","ui":{"idle_timeout_minutes":30,'
    . '"actions":[{"id":"iniciar","label":"Iniciar","when":["idle"],"fields":['
    . '{"id":"data","type":"date","label":"Data","required":true,"min_date":"2020-01-01","max_date":"2099-12-31"},'
    . '{"id":"nome","type":"text","label":"Nome","max_length":20},'
    . '{"id":"qtd","type":"number","label":"Qtd","integer":true,"min":1,"max":10},'
    . '{"id":"modo","type":"select","label":"Modo","options":[{"value":"a","label":"A"},{"value":"b","label":"B"}]},'
    . '{"id":"ativo","type":"checkbox","label":"Ativo"},'
    . '{"id":"arq","type":"file","label":"Arquivo","accept":[".xlsx"]}]},'
    . '{"id":"parar","label":"Parar","when":["running"]},{"id":"nota","label":"Nota","fields":[{"id":"texto","type":"textarea","label":"T","max_length":20000}]}],'
    . '"toolbar":["parar"],"widgets":[{"id":"estado","type":"status"},{"id":"msg","type":"message_editor","label":"Mensagem","max_length":100}]}}'

class CmdEnv extends BridgeEnv {
    ; Copia a fixture como bot.ahk e liga o bot (variaveis TEST_* valem so para este processo filho).
    AddFixture(id, fixture := "echo_bot.ahk", json := "") {
        src := FileRead(A_LineFile "\..\fixtures\" fixture, "UTF-8")
        this.AddBot(id, src, json != "" ? json : StrReplace(CmdBotJson(), '"id":"eco"', '"id":"' id '"'))
    }

    StartBot(id) {
        this.ctx.runner.Start(id)
        return WaitFor(() => this.ctx.panels.Session(id) = "running", 15000)
    }

    Cmd(id, name, args := "") {
        body := Map("name", name)
        if IsObject(args)
            body["args"] := args
        return this.Call("POST", "/api/bots/" id "/commands", "", body)
    }

    ; O bot grava received.txt enquanto o teste le: em conflito de acesso (erro 32) tenta de novo.
    Received(id) {
        f := this.root "\bots\" id "\received.txt"
        loop 20 {
            try return FileExist(f) ? FileRead(f, "UTF-8") : ""
            Sleep(25)
        }
        return ""
    }
}

RepChar(ch, n) => StrReplace(Format("{:" n "}", ""), " ", ch)

CommandCheckUnit() {
    ui := PanelSchema.Check(JSON.parse(CmdBotJson(), true))["ui"]
    AssertTrue(IsObject(ui), "ui valida")
    AssertTrue(IsObject(CommandCheck.Find(ui, "iniciar")))
    AssertEq(CommandCheck.Find(ui, "nao_existe"), "")
    AssertEq(CommandCheck.Find(ui, "msg.apagar"), "", "sufixo desconhecido do editor")
    AssertEq(CommandCheck.Find(ui, "estado.save"), "", "so message_editor gera acoes")
    for suffix in ["save", "delete", "select", "preview"]
        AssertTrue(IsObject(CommandCheck.Find(ui, "msg." suffix)), "acao gerada " suffix)
    it := CommandCheck.Find(ui, "iniciar")
    ok := CommandCheck.Args(it, Map("data", "2026-12-18", "nome", "Ana", "qtd", 3, "modo", "a", "ativo", 1), "")
    AssertEq(ok["details"].Length, 0)
    AssertTrue(ok["args"]["ativo"] == JSON.true, "checkbox normalizado")
    bad := CommandCheck.Args(it, Map("extra", 1), "")
    AssertEq(bad["details"][1]["field"], "extra", "campo desconhecido")
    base := Map("data", "2026-12-18")
    cases := [Map(), Map("data", "2026-13-40"), Map("data", "2019-12-31"), Map("data", "2026-12-18", "nome", RepChar("x", 21)),
        Map("data", "2026-12-18", "qtd", 11), Map("data", "2026-12-18", "qtd", 1.5), Map("data", "2026-12-18", "qtd", "3"),
        Map("data", "2026-12-18", "modo", "z"), Map("data", "2026-12-18", "ativo", "sim"), Map("data", "2026-12-18", "nome", "a`nb"),
        Map("data", "2026-12-18", "arq", "../x.xlsx"), Map("data", "2026-12-18", "arq", "falta.xlsx")]
    for args in cases
        AssertTrue(CommandCheck.Args(it, args, A_Temp)["details"].Length > 0, "invalido #" A_Index)
    save := CommandCheck.Find(ui, "msg.save")
    AssertEq(CommandCheck.Args(save, Map("name", "N", "text", "t"), "")["details"].Length, 0, "preset_id opcional ao salvar")
    AssertTrue(CommandCheck.Args(save, Map("name", "N", "text", RepChar("x", 101)), "")["details"].Length > 0, "texto acima do max_length do widget")
    AssertTrue(CommandCheck.Args(CommandCheck.Find(ui, "msg.delete"), Map(), "")["details"].Length > 0, "delete exige preset_id")
}

CommandsEndToEnd() {
    env := CmdEnv()
    env.AddFixture("eco")
    inbox := Handoff.For(env.ctx.cfg.HandoffDir, "eco")["inbox"]
    WriteText(inbox "\plano.xlsx", "x")
    AssertTrue(env.StartBot("eco"), "sessao abriu")
    path := "/api/bots/eco/commands"
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "nome", "Ana", "arq", "plano.xlsx"))
    AssertEq(res["status"], 200)
    AssertTrue(res["body"]["ok"] == JSON.true)
    AssertContains(res["body"]["data"]["echo"], '"name":"iniciar"')
    AssertContains(res["body"]["data"]["echo"], '"nome":"Ana"')
    lines := StrSplit(Trim(env.Received("eco"), "`n"), "`n")
    AssertEq(lines.Length, 2)
    AssertContains(lines[1], '"cmd":"config","id":1', "config e a primeira linha")
    AssertContains(lines[1], '"args":{"values":{}}')
    AssertContains(lines[2], '"cmd":"action","id":2,"name":"iniciar"')
    ; message_editor: acao gerada vale
    res := env.Cmd("eco", "msg.preview", Map("text", "oi"))
    AssertEq(res["status"], 200)
    ; 400 / 404
    AssertEq(env.Call("POST", path, "", "x")["status"], 400)
    AssertEq(env.Call("POST", path, "", Map("name", "iniciar", "extra", 1))["status"], 400)
    AssertEq(env.Cmd("eco", "nao_existe")["status"], 404, "fora da lista branca")
    AssertEq(env.Cmd("eco", "msg.apagar", Map())["status"], 404)
    AssertEq(env.Call("POST", "/api/bots/fantasma/commands", "", Map("name", "x"))["status"], 404)
    ; 422 com details
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "arq", "falta.xlsx"))
    AssertEq(res["status"], 422, "arquivo ausente na inbox")
    AssertEq(res["body"]["details"][1]["field"], "arq")
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "zzz", 1))
    AssertEq(res["status"], 422, "arg desconhecido")
    AssertEq(env.Cmd("eco", "iniciar", Map())["status"], 422, "data obrigatoria")
    AssertEq(env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "qtd", 99))["status"], 422)
    ; 409: when contra o ultimo status
    AssertEq(env.Cmd("eco", "parar")["status"], 409, "parar so vale em running")
    env.ctx.panels.Handle("eco", env.ctx.runner.runs["eco"].exec["id"], Protocol.Parse('ORCH_UI {"op":"status","state":"paused"}'))
    AssertEq(env.Cmd("eco", "iniciar", Map("data", "2026-12-18"))["status"], 409, "iniciar so vale em idle")
    ; 413: comando grande
    res := env.Cmd("eco", "nota", Map("texto", RepChar("x", 70000)))
    AssertEq(res["status"], 413)
    env.Close()
}

CommandsNotRunning() {
    env := CmdEnv()
    env.AddFixture("eco")
    AssertEq(env.Cmd("eco", "iniciar", Map("data", "2026-12-18"))["status"], 409, "parado")
    env.AddBot("sem", "Sleep(10)", '{"id":"sem","name":"Sem painel"}')
    AssertEq(env.Cmd("sem", "x")["status"], 404, "bot sem ui")
    env.Close()
}

CommandsAckTimeoutAndRefusal() {
    env := CmdEnv()
    env.AddFixture("eco")
    EnvSet("TEST_NOACK", "1")
    AssertTrue(env.StartBot("eco"))
    EnvSet("TEST_NOACK", "")
    old := CommandRoutes.AckTimeoutMs
    CommandRoutes.AckTimeoutMs := 600
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18"))
    CommandRoutes.AckTimeoutMs := old
    AssertEq(res["status"], 504)
    AssertFalse(env.ctx.panels.panels["eco"].acks.Has(2), "registro do ACK do comando descartado")
    env.ctx.runner.Stop("eco")
    WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000)
    env.ctx.runner.Start("eco")
    WaitFor(() => env.ctx.panels.Session("eco") = "running", 15000)
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "nome", "recusar"))
    AssertEq(res["status"], 422, "ok:false vira 422")
    AssertEq(res["body"]["error"], "nao")
    env.Close()
}

CommandsQueueFull() {
    env := CmdEnv()
    env.AddFixture("mudo", "deaf_bot.ahk")
    AssertTrue(env.StartBot("mudo"))
    flag := { fired: false }
    SetTimer(() => flag.fired := true, -50)
    big := Map("text", RepChar("x", 30000))
    accepted := 0
    full := false
    t0 := A_TickCount
    loop 70 {  ; ~2 MB de tentativas
        try {
            env.ctx.runner.Send("mudo", "action", "msg.preview", big)
            accepted += 1
        } catch as e {
            if (e is RunnerError && e.kind = "queue_full")
                full := true
            else
                throw e
        }
    }
    AssertTrue(full, "queue_full")
    AssertTrue(accepted > 0 && accepted < 20, "aceitou so ate o limite: " accepted)
    AssertTrue(A_TickCount - t0 < 3000, "nao bloqueou")
    AssertTrue(WaitFor(() => flag.fired, 2000), "timers continuam rodando")
    loop 200 {  ; completa com comandos pequenos ate o limite de 64 comandos
        try env.ctx.runner.Send("mudo", "action", "msg.preview", Map("text", "oi"))
        catch
            break
    }
    res := env.Cmd("mudo", "msg.preview", Map("text", "oi"))
    AssertEq(res["status"], 503)
    AssertFalse(env.ctx.panelSend.Call("mudo", "ping", Map()), "panelSend devolve false com a fila cheia")
    env.Close()
}

CommandsPartialDrain() {
    env := CmdEnv()
    env.AddFixture("eco")
    EnvSet("TEST_SLOW", "1500")
    env.ctx.runner.Start("eco")
    EnvSet("TEST_SLOW", "")
    big := Map("text", RepChar("y", 50000))
    loop 5
        env.ctx.runner.Send("eco", "action", "msg.preview", big)
    AssertTrue(env.ctx.runner.runs["eco"].outBytes > 0, "sobrou fila (pipe de 64 KB)")
    AssertTrue(WaitFor(() => env.ctx.runner.runs["eco"].outq.Length = 0, 15000), "Pump esvaziou a fila")
    ok := WaitFor(() => StrSplit(Trim(env.Received("eco"), "`n"), "`n").Length = 6, 15000)
    AssertTrue(ok, "config + 5 comandos chegaram")
    env.Close()
}

CommandsShutdown() {
    env := CmdEnv()
    env.AddFixture("eco")
    AssertTrue(env.StartBot("eco"))
    t0 := A_TickCount
    env.ctx.runner.Stop("eco")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000))
    AssertTrue(FileExist(env.root "\bots\eco\shutdown.txt") != "", "bot recebeu shutdown")
    AssertTrue(A_TickCount - t0 < 4500, "saiu sozinho, sem esperar a forca")
    AssertEq(env.ctx.store.LastExecution("eco")["status"], "stopped")
    AssertContains(env.Received("eco"), '"reason":"operador"')
    ; bot que ignora o shutdown: forca depois da espera
    oldS := Runner.ShutdownGraceMs
    oldF := Runner.StopGraceMs
    Runner.ShutdownGraceMs := 500
    Runner.StopGraceMs := 600
    FileDelete(env.root "\bots\eco\shutdown.txt")
    EnvSet("TEST_IGNORE", "1")
    AssertTrue(env.StartBot("eco"))
    EnvSet("TEST_IGNORE", "")
    env.ctx.runner.Stop("eco")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000))
    Runner.ShutdownGraceMs := oldS
    Runner.StopGraceMs := oldF
    AssertTrue(FileExist(env.root "\bots\eco\shutdown.txt") != "", "recebeu shutdown mas ignorou")
    AssertEq(env.ctx.store.LastExecution("eco")["status"], "stopped")
    ; fila cheia: sem como mandar shutdown, vai direto para o caminho de forca
    env.AddFixture("mudo", "deaf_bot.ahk")
    AssertTrue(env.StartBot("mudo"))
    loop 20 {
        try env.ctx.runner.Send("mudo", "action", "msg.preview", Map("text", RepChar("x", 30000)))
    }
    Runner.StopGraceMs := 600
    env.ctx.runner.Stop("mudo")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("mudo"), 15000), "forcado mesmo com a fila cheia")
    Runner.StopGraceMs := oldF
    env.Close()
}

CommandsPanelSendAndProtocol1() {
    env := CmdEnv()
    env.AddFixture("eco")
    AssertTrue(env.StartBot("eco"))
    AssertTrue(env.ctx.panels.Send("eco", "ping", Map()), "painel entrega via panelSend")
    AssertTrue(WaitFor(() => InStr(env.Received("eco"), '"cmd":"ping"'), 5000))
    AssertFalse(env.ctx.panelSend.Call("fantasma", "ping", Map()), "bot que nao roda")
    env.AddBot("antigo", "Sleep(20000)")
    env.ctx.runner.Start("antigo")
    try {
        env.ctx.runner.Send("antigo", "ping", "", Map())
        AssertTrue(false, "devia lancar")
    } catch as e {
        AssertEq(e.kind, "no_stdin", "protocolo 1 nao tem stdin")
    }
    env.Close()
}

CommandsPrivacyAndTouch() {
    env := CmdEnv()
    env.AddFixture("eco")
    AssertTrue(env.StartBot("eco"))
    clock := { t: 2000000000 }
    env.ctx.panels.Clock := () => clock.t
    secret := "maria.silva@example.com"
    res := env.Cmd("eco", "iniciar", Map("data", "2026-12-18", "nome", "Maria"))
    AssertEq(res["status"], 200)
    res := env.Cmd("eco", "nota", Map("texto", secret))
    AssertEq(res["status"], 200)
    AssertContains(res["body"]["data"]["echo"], secret, "a resposta ao operador tem o dado real")
    AssertEq(env.ctx.panels.panels["eco"].lastActivity, 2000000000, "Touch zera o relogio de ociosidade")
    env.ctx.runner.Stop("eco")
    WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000)
    all := ""
    for l in env.ctx.store.Logs(Map("limit", 2000))
        all .= l["message"] "`n"
    AssertNotContains(all, secret)
    AssertNotContains(all, "Maria")
    AssertNotContains(all, "2026-12-18")
    env.Close()
}

CommandsPendingAndCancel() {
    env := CmdEnv()
    env.AddFixture("eco")
    EnvSet("TEST_NOACK", "1")
    AssertTrue(env.StartBot("eco"))
    EnvSet("TEST_NOACK", "")
    old := CommandRoutes.AckTimeoutMs
    CommandRoutes.AckTimeoutMs := 1500
    box := { res: "" }
    env.router.Handle(Map("method", "POST", "path", "/api/bots/eco/commands", "body", Map("name", "iniciar", "args", Map("data", "2026-12-18"))), (r) => box.res := r)
    second := env.Cmd("eco", "nota", Map("texto", "a"))
    AssertEq(second["status"], 409, "segunda acao enquanto a primeira espera o ACK")
    AssertContains(second["body"]["error"], "pendente")
    AssertEq(env.Cmd("eco", "msg.preview", Map("text", "oi"))["status"], 504, "previa nao e bloqueada (e, sem ACK, expira)")
    AssertTrue(WaitFor(() => IsObject(box.res), 8000))
    CommandRoutes.AckTimeoutMs := old
    AssertEq(box.res["status"], 504)
    AssertContains(box.res["body"]["error"], "executado", "ja saiu pelo pipe: resultado desconhecido")
    AssertFalse(env.ctx.cmdPending.Has("eco"), "pendencia liberada")
    env.ctx.runner.Stop("eco")
    WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000)
    ; fila: so cancela o que nao teve nenhum byte escrito
    env.AddFixture("mudo", "deaf_bot.ahk")
    AssertTrue(env.StartBot("mudo"))
    execId := env.ctx.runner.ExecId("mudo")
    ids := []
    loop 20 {
        try ids.Push(env.ctx.runner.Send("mudo", "action", "msg.preview", Map("text", RepChar("x", 40000))))
        catch
            break
    }
    q := env.ctx.runner.runs["mudo"].outq
    before := q.Length
    AssertTrue(before >= 2 && q[1].off > 0, "cabeca da fila parcialmente escrita")
    AssertFalse(env.ctx.runner.CancelQueued("mudo", q[1].id, execId), "ja saiu em parte")
    AssertFalse(env.ctx.runner.CancelQueued("mudo", ids[ids.Length], execId + 1), "outra execucao")
    last := q[q.Length]
    bytes := env.ctx.runner.runs["mudo"].outBytes
    AssertTrue(env.ctx.runner.CancelQueued("mudo", last.id, execId), "nada escrito: sai da fila")
    AssertEq(q.Length, before - 1)
    AssertEq(env.ctx.runner.runs["mudo"].outBytes, bytes - last.len)
    AssertEq(NumGet(last.buf, 0, "UChar"), 0, "buffer zerado")
    ; CancelAck com execucao diferente nao apaga
    env.ctx.panels.ExpectAck("mudo", 77, (a) => 0)
    env.ctx.panels.CancelAck("mudo", 77, execId + 1)
    AssertTrue(env.ctx.panels.panels["mudo"].acks.Has(77))
    env.ctx.panels.CancelAck("mudo", 77, execId)
    AssertFalse(env.ctx.panels.panels["mudo"].acks.Has(77))
    env.Close()
}

CommandsStrictInput() {
    ui := PanelSchema.Check(JSON.parse(CmdBotJson(), true))["ui"]
    AssertFalse(Handoff.SafeName("plano.xlsx`n"), "quebra de linha final")
    it := CommandCheck.Find(ui, "iniciar")
    AssertTrue(CommandCheck.Args(it, Map("data", "2026-12-18`n"), "")["details"].Length > 0, "data com quebra de linha")
    res := CommandCheck.Args(it, Map(RepChar("k", 100) "<b>", 1), "")
    field := res["details"][1]["field"]
    AssertTrue(StrLen(field) <= 40 && !InStr(field, "<"), "campo desconhecido truncado e limpo")
    AssertEq(CommandCheck.Find(ui, "msg.SAVE"), "", "sufixo em maiusculas")
    AssertEq(CommandCheck.Find(ui, "MSG.save"), "", "id do widget em maiusculas")
}

CommandsBridgeAndNul() {
    env := BridgeEnv()
    env.AddBot("eco", "Sleep(10)", StrReplace(CmdBotJson(), '"id":"eco"', '"id":"eco"'))
    big := RepChar("x", 300000)
    env.bridge.OnRaw('{"kind":"req","id":9,"method":"POST","path":"/api/bots/eco/commands","body":{"name":"nota","args":{"texto":"' big '"}}}')
    Critical "Off"  ; OnRaw liga Critical; sem isso os timers do Pump nao rodam neste teste
    AssertEq(env.sent[1]["id"], 9)
    AssertEq(env.sent[1]["status"], 413)
    env.AddBot("nulo", 'FileAppend(FileOpen("*", "r").AtEOF ? "ORCH_LOG INFO stdin-eof" : "ORCH_LOG INFO stdin-dados", "*", "UTF-8-RAW")')
    env.ctx.runner.Start("nulo")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("nulo"), 15000), "bot sem stdin terminou")
    txt := ""
    WaitFor(() => env.ctx.store.Logs(Map("bot", "nulo", "limit", 50)).Length >= 3, 3000)
    for l in env.ctx.store.Logs(Map("bot", "nulo", "limit", 50))
        txt .= l["message"] "`n"
    AssertContains(txt, "stdin-eof", "stdin NUL: fim de arquivo imediato")
    env.Close()
}
