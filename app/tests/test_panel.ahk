#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_bridge.ahk"
#Include "%A_LineFile%\..\..\lib\core\panel_store.ahk"
#Include "%A_LineFile%\..\..\lib\core\applog.ahk"

Test("painel: parser reconhece ORCH_UI/RESULT/PROMPT/ACK e nunca vira texto", PanelParse)
Test("painel: status, set, rows, log e clear viram foto com seq", PanelUiOps)
Test("painel: set e rows rejeitam chave, coluna e valor invalidos", PanelUiInvalid)
Test("painel: tabela com upsert, remocao, ordem e limite de linhas", PanelTableLimits)
Test("painel: log em anel", PanelLogRing)
Test("painel: resultados em partes, atalho, duplicado e incompleto", PanelResults)
Test("painel: limite de 20 resultados e de linhas somadas", PanelResultLimits)
Test("painel: no maximo 4 perguntas pendentes", PanelPrompts)
Test("painel: ORCH_ACK entregue ao registro e ignorado se desconhecido", PanelAcks)
Test("painel: limites de memoria por painel e total", PanelMemoryLimits)
Test("painel: ociosidade e limite de 24 h mandam shutdown", PanelWatch)
Test("painel: lote do evento mescla, conta linhas e pede resync", PanelBatchMerge)
Test("painel: ponte manda evento panel em lote com seq", PanelBridgeEvent)
Test("painel: rotas GET e DELETE do painel", PanelRoutesSnapshot)
Test("painel: rota de resposta de pergunta (400/404/409/503/200)", PanelRoutesPrompt)
Test("painel: dado real so no painel (nada em logs, estado, execucao ou arquivos)", PanelLeak)
Test("painel: linha invalida vira aviso fixo uma vez, sem conteudo", PanelInvalidLine)

JStr(text) => '"' text '"'

TestPush(list, item) {
    list.Push(item)
    return true
}

; Painel isolado: relogio e emissor falsos.
class PanelEnv {
    __New(ui := "") {
        this.pub := CapturePub()
        this.ps := PanelStore(this.pub)
        this.t := 2000000000
        this.sent := []
        this.sendOk := true
        this.ps.Clock := ObjBindMethod(this, "Now")
        this.ps.Sender := ObjBindMethod(this, "FakeSend")
        this.ps.Begin("b1", 1, IsObject(ui) ? ui : PanelEnv.Schema())
    }

    Now() => this.t

    FakeSend(botId, cmd, args) {
        if !this.sendOk
            return false
        this.sent.Push([botId, cmd, args])
        return true
    }

    ; Esquema ui minimo (contrato BOT-PANEL.md secao 4.1).
    static Schema() => Map("idle_timeout_minutes", 5, "widgets", [
        Map("id", "estado", "type", "status"),
        Map("id", "resumo", "type", "stats", "items", [Map("id", "total", "label", "Total"), Map("id", "enviados", "label", "Enviados")]),
        Map("id", "progresso", "type", "progress"),
        Map("id", "dica", "type", "text"),
        Map("id", "fila", "type", "table", "key", "ficha", "max_rows", 3,
            "columns", [Map("id", "ficha"), Map("id", "nome"), Map("id", "status")]),
        Map("id", "log", "type", "log", "max_lines", 50)])

    ; Entrega uma linha de stdout ao painel; devolve o motivo do aviso ("" se aceitou).
    Line(text, botId := "b1", execId := 1) => this.ps.Handle(botId, execId, Protocol.Parse(text))

    Snap(botId := "b1") => this.ps.Snapshot(botId)
}

; ------------------------------------------------------------------ parser

PanelParse() {
    m := Protocol.Parse('ORCH_UI {"op":"status","state":"idle"}')
    AssertEq(m["kind"], "panel")
    AssertEq(m["panel"], "ui")
    AssertEq(m["data"]["op"], "status")
    AssertEq(Protocol.Parse('ORCH_RESULT {"op":"end","id":"a"}')["panel"], "result")
    AssertEq(Protocol.Parse('ORCH_PROMPT {"id":"p1"}')["panel"], "prompt")
    AssertEq(Protocol.Parse('ORCH_ACK {"id":1,"ok":true}')["panel"], "ack")
    AssertEq(Protocol.Parse('ORCH_UI{"op":"status","state":"idle"}')["kind"], "panel", "sem espaco apos o prefixo")
    for line in ['ORCH_UI {nao e json', 'ORCH_UI', 'ORCH_UI []', 'ORCH_UI "texto"', 'ORCH_RESULT {"op":"begin" …[linha truncada]',
        'ORCH_PROMPT segredo joao@x.com', 'ORCH_ACK ']{
        m := Protocol.Parse(line)
        AssertEq(m["kind"], "panelInvalid", line)
        AssertTrue(m["reason"] != "", "motivo fixo")
        AssertNotContains(m["reason"], "joao@x.com")
        AssertFalse(m.Has("text"), "nunca vira texto de log")
    }
    AssertEq(Protocol.Parse("ORCH_UIX algo")["kind"], "text", "outro prefixo continua texto")
    AssertEq(Protocol.Parse("ORCH_LOG INFO oi")["kind"], "log")
}

; ------------------------------------------------------------------ operacoes de UI

PanelUiOps() {
    env := PanelEnv()
    s := env.Snap()
    AssertEq(s["session"], "starting")
    AssertEq(s["state"], "starting")
    AssertEq(s["seq"], 0)
    AssertEq(env.Line('ORCH_UI {"op":"status","state":"idle"}'), "")
    s := env.Snap()
    AssertEq(s["session"], "running", "primeiro status libera o painel")
    AssertEq(s["state"], "idle")
    AssertEq(env.Line('ORCH_UI {"op":"status","state":"running","message":"Pesquisando","current":"Contrato 4410"}'), "")
    AssertEq(env.Line('ORCH_UI {"op":"set","values":{"total":120,"enviados":30,"dica":"Abra o Chrome","progresso":{"current":30,"total":120,"label":"30/120"}}}'), "")
    AssertEq(env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"Ana","status":"pendente"}]}'), "")
    AssertEq(env.Line('ORCH_UI {"op":"log","level":"warn","message":"Ficha 1 sem e-mail"}'), "")
    s := env.Snap()
    AssertEq(s["status"]["message"], "Pesquisando")
    AssertEq(s["status"]["current"], "Contrato 4410")
    AssertEq(s["values"]["total"], 120)
    AssertEq(s["values"]["dica"], "Abra o Chrome")
    AssertEq(s["values"]["progresso"]["current"], 30)
    AssertEq(s["tables"]["fila"]["rows"][1]["nome"], "Ana")
    AssertEq(s["log"].Length, 1)
    AssertEq(s["log"][1]["level"], "warn")
    AssertEq(s["log"][1]["message"], "Ficha 1 sem e-mail")
    AssertTrue(s["seq"] >= 6, "seq cresce a cada operacao aplicada")
    last := env.pub.events[env.pub.events.Length][2]
    AssertEq(last["seq"], s["seq"])
    AssertEq(last["bot_id"], "b1")
    AssertEq(last["execution_id"], 1)
    AssertEq(env.pub.events[env.pub.events.Length][1], "panel")
    AssertEq(env.Line('ORCH_UI {"op":"clear","target":"fila"}'), "")
    AssertEq(env.Snap()["tables"]["fila"]["rows"].Length, 0)
    AssertEq(env.Line('ORCH_UI {"op":"clear","target":"log"}'), "")
    AssertEq(env.Snap()["log"].Length, 0)
    AssertEq(env.Snap()["values"]["total"], 120, "clear de alvo nao mexe nos valores")
    AssertEq(env.Line('ORCH_UI {"op":"clear","target":"*"}'), "")
    AssertEq(env.Snap()["values"].Count, 0, "clear * limpa tudo")
}

PanelUiInvalid() {
    env := PanelEnv()
    AssertEq(env.Line('ORCH_UI {"op":"zzz"}'), "operação desconhecida")
    AssertEq(env.Line('ORCH_UI {"op":"status","state":"voando"}'), "estado inválido")
    AssertEq(env.Line('ORCH_UI {"op":"set"}'), "valores ausentes")
    AssertEq(env.Line('ORCH_UI {"op":"set","values":{"naoexiste":1}}'), "chave desconhecida", "chave desconhecida e ignorada")
    AssertFalse(env.Snap()["values"].Has("naoexiste"))
    AssertNotContains(Jsn.Dump(env.Snap()["limits"]), "naoexiste", "sem conteudo no limite")
    AssertEq(env.Line('ORCH_UI {"op":"set","values":{"dica":' JStr(Format("{:501}", "x")) '}}'), "valor inválido", "texto acima de 500 e ignorado")
    AssertFalse(env.Snap()["values"].Has("dica"))
    AssertEq(env.Line('ORCH_UI {"op":"rows","table":"outra","rows":[{"ficha":"1"}]}'), "tabela desconhecida")
    AssertEq(env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"nome":"sem chave"}]}'), "linha sem chave", "linha sem a coluna key e ignorada")
    AssertEq(env.Snap()["tables"]["fila"]["rows"].Length, 0)
    AssertEq(env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","coluna_fantasma":"x"}]}'), "coluna desconhecida")
    AssertFalse(env.Snap()["tables"]["fila"]["rows"][1].Has("coluna_fantasma"))
    AssertEq(env.Line('ORCH_UI {"op":"log","level":"info","message":' JStr(Format("{:2100}", "y")) '}'), "", "log longo e truncado")
    AssertTrue(StrLen(env.Snap()["log"][1]["message"]) <= 2001)
    AssertEq(env.Line('ORCH_UI {"op":"log","level":"grave","message":"x"}'), "nível inválido")
    AssertEq(env.Line('ORCH_UI {"op":"status","state":"running"}', "b1", 99), "", "execucao antiga e ignorada")
    AssertEq(env.Line('ORCH_UI {"op":"status","state":"running"}', "sem_painel"), "bot sem painel")
}

PanelTableLimits() {
    env := PanelEnv()
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"A","status":"x"},{"ficha":"2","nome":"B","status":"x"}]}')
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","status":"enviado"}]}')
    rows := env.Snap()["tables"]["fila"]["rows"]
    AssertEq(rows.Length, 2)
    AssertEq(rows[1]["status"], "enviado", "upsert mescla colunas")
    AssertEq(rows[1]["nome"], "A")
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"3","nome":"C"}],"remove":["1"]}')
    rows := env.Snap()["tables"]["fila"]["rows"]
    AssertEq(rows.Length, 2)
    AssertEq(rows[1]["ficha"], "2", "ordem de insercao")
    AssertEq(rows[2]["ficha"], "3")
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1"}]}')
    AssertEq(env.Snap()["tables"]["fila"]["rows"][3]["ficha"], "1", "chave removida volta no fim")
    seq := env.Snap()["seq"]
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"4"},{"ficha":"5"}]}')
    s := env.Snap()
    AssertEq(s["tables"]["fila"]["rows"].Length, 3, "max_rows = 3")
    AssertTrue(s["tables"]["fila"]["truncated"] == JSON.true)
    AssertEq(s["limits"].Length, 1)
    AssertEq(s["limits"][1]["target"], "fila")
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"6"}]}')
    AssertEq(env.Snap()["limits"].Length, 1, "um aviso por alvo")
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"2","status":"ok"}]}')
    AssertEq(env.Snap()["tables"]["fila"]["rows"][1]["status"], "ok", "atualizar linha existente continua valendo")
    rows501 := ""
    loop 501
        rows501 .= (A_Index > 1 ? "," : "") '{"ficha":"' A_Index '"}'
    env2 := PanelEnv()
    AssertEq(env2.Line('ORCH_UI {"op":"rows","table":"fila","rows":[' rows501 ']}'), "linhas demais", "mais de 500 linhas por mensagem")
}

PanelLogRing() {
    env := PanelEnv()
    loop 60
        env.Line('ORCH_UI {"op":"log","level":"info","message":"linha ' A_Index '"}')
    entries := env.Snap()["log"]
    AssertEq(entries.Length, 50, "max_lines")
    AssertEq(entries[1]["message"], "linha 11")
    AssertEq(entries[50]["message"], "linha 60")
}

; ------------------------------------------------------------------ resultados

PanelResults() {
    env := PanelEnv()
    begin := 'ORCH_RESULT {"op":"begin","id":"lote-1","title":"Lote 1","columns":[{"id":"contrato","label":"Contrato"},{"id":"status","label":"Status"}],"status_column":"status"}'
    AssertEq(env.Line(begin), "")
    AssertEq(env.Line('ORCH_RESULT {"op":"rows","id":"lote-1","rows":[["4410","Aberto"],["4411",7]]}'), "")
    AssertEq(env.Line('ORCH_RESULT {"op":"end","id":"lote-1","summary":"2 achados"}'), "")
    r := env.Snap()["results"][1]
    AssertEq(r["id"], "lote-1")
    AssertEq(r["title"], "Lote 1")
    AssertEq(r["rows"].Length, 2)
    AssertEq(r["rows"][2][2], 7)
    AssertEq(r["summary"], "2 achados")
    AssertEq(r["status_column"], "status")
    AssertTrue(r["incompleto"] == JSON.false)
    last := env.pub.events[env.pub.events.Length][2]["op"]
    AssertEq(last["op"], "result")
    AssertEq(last["result"]["row_count"], 2)
    AssertFalse(last["result"].Has("rows"), "evento sem as linhas")
    AssertEq(env.Line(begin), "resultado repetido", "id ja usado")
    AssertEq(env.Line('ORCH_RESULT {"op":"rows","id":"lote-1","rows":[["9","x"]]}'), "resultado já encerrado")
    AssertEq(env.Line('ORCH_RESULT {"op":"rows","id":"nada","rows":[["9","x"]]}'), "resultado desconhecido")
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"curto","title":"T","columns":[{"id":"a","label":"A"}],"rows":[["1"],["2"]],"end":true,"summary":"ok"}'), "")
    AssertEq(env.Snap()["results"][2]["rows"].Length, 2, "atalho begin com rows e end")
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"ruim id","title":"T","columns":[{"id":"a","label":"A"}]}'), "id inválido")
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"semcols","title":"T","columns":[]}'), "colunas inválidas")
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"scol","title":"T","columns":[{"id":"a","label":"A"}],"status_column":"b"}'), "coluna de status inválida")
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"aberto","title":"T","columns":[{"id":"a","label":"A"},{"id":"b","label":"B"}]}'), "")
    AssertEq(env.Line('ORCH_RESULT {"op":"rows","id":"aberto","rows":[["so uma coluna"]]}'), "linha com número de colunas errado")
    AssertEq(env.Line('ORCH_RESULT {"op":"rows","id":"aberto","rows":[["1","2"]]}'), "")
    env.ps.End("b1", 1, "success")
    AssertTrue(env.Snap()["results"][3]["incompleto"] == JSON.true, "sem end quando o processo termina")
    AssertEq(env.Snap()["session"], "ended")
}

PanelResultLimits() {
    env := PanelEnv()
    loop 21 {
        env.Line('ORCH_RESULT {"op":"begin","id":"r' A_Index '","title":"T","columns":[{"id":"a","label":"A"}],"rows":[["1"]],"end":true}')
    }
    s := env.Snap()
    AssertEq(s["results"].Length, 20, "o mais antigo sai")
    AssertEq(s["results"][1]["id"], "r2")
    AssertEq(s["limits"].Length, 1)
    AssertEq(s["limits"][1]["target"], "results")
    env2 := PanelEnv()
    env2.ps.MaxResultRows := 5
    env2.Line('ORCH_RESULT {"op":"begin","id":"g","title":"T","columns":[{"id":"a","label":"A"}]}')
    env2.Line('ORCH_RESULT {"op":"rows","id":"g","rows":[["1"],["2"],["3"]]}')
    env2.Line('ORCH_RESULT {"op":"rows","id":"g","rows":[["4"],["5"],["6"]]}')
    AssertEq(env2.Snap()["results"][1]["rows"].Length, 3, "lote que estoura e descartado inteiro")
    AssertEq(env2.Snap()["limits"].Length, 1)
}

; ------------------------------------------------------------------ perguntas e ACK

PanelPrompts() {
    env := PanelEnv()
    loop 4 {
        AssertEq(env.Line('ORCH_PROMPT {"id":"p' A_Index '","kind":"confirm","title":"Confirmar","message":"Detectados 42 contratos. Iniciar?","ok_label":"Iniciar"}'), "")
    }
    s := env.Snap()
    AssertEq(s["prompts"].Length, 4)
    AssertEq(s["prompts"][1]["id"], "p1")
    AssertEq(s["prompts"][1]["message"], "Detectados 42 contratos. Iniciar?")
    AssertEq(env.Line('ORCH_PROMPT {"id":"p5","kind":"confirm","title":"T","message":"M"}'), "perguntas pendentes demais")
    AssertEq(env.Snap()["prompts"].Length, 4)
    AssertEq(env.sent.Length, 1)
    AssertEq(env.sent[1][2], "prompt_reply")
    AssertEq(env.sent[1][3]["prompt_id"], "p5")
    AssertTrue(env.sent[1][3]["answer"] == JSON.false, "o SDK recebe answer false")
    AssertEq(env.Line('ORCH_PROMPT {"id":"p1","kind":"confirm","title":"T","message":"M"}'), "pergunta repetida")
    AssertEq(env.Line('ORCH_PROMPT {"id":"p 9","kind":"confirm","title":"T","message":"M"}'), "id inválido")
    AssertEq(env.Line('ORCH_PROMPT {"id":"p9","kind":"outro","title":"T","message":"M"}'), "tipo de pergunta inválido")
    AssertEq(env.Line('ORCH_PROMPT {"id":"p9","kind":"confirm","title":"T"}'), "mensagem ausente")
    AssertTrue(env.ps.TakePrompt("b1", "p2"))
    AssertFalse(env.ps.TakePrompt("b1", "p2"), "ja respondida")
    AssertEq(env.Snap()["prompts"].Length, 3)
    last := env.pub.events[env.pub.events.Length][2]["op"]
    AssertEq(last["op"], "prompt_closed")
    AssertEq(last["id"], "p2")
    env.ps.End("b1", 1, "success")
    AssertEq(env.Snap()["prompts"].Length, 0, "sessao encerrada some com as perguntas")
}

PanelAcks() {
    env := PanelEnv()
    got := []
    env.ps.ExpectAck("b1", 7, (ack) => got.Push(ack))
    AssertEq(env.Line('ORCH_ACK {"id":7,"ok":true,"data":{"text":"Olá Maria"}}'), "")
    AssertEq(got.Length, 1)
    AssertTrue(got[1]["ok"])
    AssertEq(got[1]["data"]["text"], "Olá Maria")
    AssertEq(env.Line('ORCH_ACK {"id":7,"ok":true}'), "", "ACK repetido e ignorado")
    AssertEq(got.Length, 1)
    AssertEq(env.Line('ORCH_ACK {"id":99,"ok":true}'), "", "id desconhecido e ignorado")
    env.ps.ExpectAck("b1", 8, (ack) => got.Push(ack))
    env.Line('ORCH_ACK {"id":8,"ok":false,"error":"O lote já está rodando."}')
    AssertFalse(got[2]["ok"])
    AssertEq(got[2]["error"], "O lote já está rodando.")
    AssertEq(env.Line('ORCH_ACK {"id":"x","ok":true}'), "ACK inválido")
    AssertEq(env.Line('ORCH_ACK {"id":9}'), "ACK inválido")
    env.ps.ExpectAck("b1", 10, (ack) => got.Push(ack))
    env.Line('ORCH_ACK {"id":10,"ok":false,"error":' JStr(Format("{:600}", "e")) '}')
    AssertEq(StrLen(got[3]["error"]), 501, "erro truncado em 500")
    env.ps.ExpectAck("b1", 11, (ack) => got.Push(ack))
    AssertEq(env.Line('ORCH_ACK {"id":11,"ok":true,"data":{"t":' JStr(Format("{:33000}", "d")) '}}'), "ACK inválido", "data acima de 32 KB")
    AssertEq(got.Length, 3)
    env.ps.End("b1", 1, "success")
    AssertEq(got.Length, 4, "a sessao terminou: quem espera recebe falha")
    AssertFalse(got[4]["ok"])
}

; ------------------------------------------------------------------ memoria, ociosidade

PanelMemoryLimits() {
    env := PanelEnv()
    env.ps.MaxPanelBytes := 5000
    big := Format("{:1000}", "z")
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"' big '"}]}')
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"2","nome":"' big '"}]}')
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"3","nome":"' big '"}]}')
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"3","nome":"' big '"}]}')
    s := env.Snap()
    AssertEq(s["tables"]["fila"]["rows"].Length, 2, "terceira linha estoura 5000")
    AssertEq(s["limits"].Length, 1, "um aviso so")
    env.Line('ORCH_UI {"op":"clear","target":"fila"}')
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"' big '"}]}')
    AssertEq(env.Snap()["tables"]["fila"]["rows"].Length, 1, "clear devolve a memoria")
    ; total de todos os paineis
    env3 := PanelEnv()
    env3.ps.MaxTotalBytes := 3500
    env3.ps.Begin("b2", 5, PanelEnv.Schema())
    env3.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"' big '"}]}')
    env3.Line('ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"1","nome":"' big '"}]}', "b2", 5)
    AssertEq(env3.Snap("b1")["tables"]["fila"]["rows"].Length, 1)
    AssertEq(env3.Snap("b2")["tables"]["fila"]["rows"].Length, 0, "total de 32 MB (aqui 3500) vale entre paineis")
    AssertEq(env3.Snap("b2")["limits"].Length, 1)
    AssertEq(env3.ps.Delete("b1"), "running", "so apaga com a sessao encerrada")
    env3.ps.End("b1", 1, "success")
    AssertEq(env3.ps.Delete("b1"), "ok")
    AssertEq(env3.ps.Total(), 0, "tudo devolvido")
    AssertEq(env3.ps.Delete("b1"), "missing")
}

PanelWatch() {
    env := PanelEnv()
    env.Line('ORCH_UI {"op":"status","state":"idle"}')
    env.ps.Watch()
    AssertEq(env.sent.Length, 0)
    env.t += 4 * 60
    env.ps.Watch()
    AssertEq(env.sent.Length, 0, "ainda dentro dos 5 min")
    env.ps.Touch("b1")
    env.t += 4 * 60
    env.ps.Watch()
    AssertEq(env.sent.Length, 0, "comando do operador zera o relogio")
    env.t += 2 * 60
    warns := []
    env.ps.Warn := (botId, execId, text) => warns.Push([botId, execId, text])
    env.ps.Watch()
    AssertEq(env.sent.Length, 1)
    AssertEq(env.sent[1][2], "shutdown")
    AssertEq(env.sent[1][3]["reason"], "ocioso")
    AssertEq(warns.Length, 1)
    env.ps.Watch()
    AssertEq(env.sent.Length, 1, "shutdown so uma vez")
    ; em execucao nao e ocioso
    env2 := PanelEnv()
    env2.Line('ORCH_UI {"op":"status","state":"running"}')
    env2.t += 600
    env2.ps.Watch()
    AssertEq(env2.sent.Length, 0, "running nao conta como ocioso")
    ; 24 h
    env2.t += 24 * 3600 - 590
    env2.ps.Watch()
    AssertEq(env2.sent.Length, 1)
    AssertEq(env2.sent[1][3]["reason"], "limite_24h")
    ; sem emissor: tenta de novo depois
    env3 := PanelEnv()
    env3.Line('ORCH_UI {"op":"status","state":"idle"}')
    env3.sendOk := false
    env3.t += 6 * 60
    env3.ps.Watch()
    env3.sendOk := true
    env3.ps.Watch()
    AssertEq(env3.sent.Length, 1, "se a fila estava cheia, tenta no proximo ciclo")
    ; painel encerrado com 24 h some
    env4 := PanelEnv()
    env4.ps.End("b1", 1, "success")
    env4.t += 24 * 3600 + 1
    env4.ps.Watch()
    AssertFalse(env4.ps.Has("b1"))
    AssertEq(env4.ps.Total(), 0)
}

; ------------------------------------------------------------------ lote do evento

PanelBatchMerge() {
    b := PanelBatcher()
    add := (seq, op) => b.Add(Map("bot_id", "b1", "execution_id", 1, "seq", seq, "op", op))
    add(1, Map("op", "status", "state", "running", "message", "a", "current", ""))
    add(2, Map("op", "set", "values", Map("x", 1, "y", 1)))
    add(3, Map("op", "set", "values", Map("x", 2)))
    add(4, Map("op", "rows", "table", "t", "key", "k", "rows", [Map("k", "1", "v", "a")], "remove", []))
    add(5, Map("op", "rows", "table", "t", "key", "k", "rows", [Map("k", "1", "w", "b"), Map("k", "2", "v", "c")], "remove", []))
    add(6, Map("op", "rows", "table", "t", "key", "k", "rows", [], "remove", ["2"]))
    add(7, Map("op", "status", "state", "paused", "message", "b", "current", ""))
    add(8, Map("op", "log", "level", "info", "message", "l1", "ts", "t1"))
    add(9, Map("op", "log", "level", "warn", "message", "l2", "ts", "t2"))
    evs := b.Flush()
    AssertEq(evs.Length, 1)
    d := evs[1]
    AssertEq(d["seq_from"], 1)
    AssertEq(d["seq_to"], 9)
    AssertFalse(d.Has("resync"))
    kinds := Map()
    for op in d["ops"]
        kinds[op["op"]] := op
    AssertEq(d["ops"].Length, 4, "status, set, rows e log mesclados")
    AssertEq(kinds["status"]["state"], "paused", "status: so o ultimo")
    AssertEq(kinds["set"]["values"]["x"], 2, "set: o ultimo vence")
    AssertEq(kinds["set"]["values"]["y"], 1)
    AssertEq(kinds["rows"]["rows"].Length, 1, "rows mescladas por chave")
    AssertEq(kinds["rows"]["rows"][1]["v"], "a")
    AssertEq(kinds["rows"]["rows"][1]["w"], "b")
    AssertEq(kinds["rows"]["remove"][1], "2", "linha criada e removida no lote vira so remocao")
    AssertEq(kinds["log"]["entries"].Length, 2)
    AssertEq(b.Flush().Length, 0, "nada pendente")
    ; clear separa o que veio antes do que veio depois
    add(10, Map("op", "set", "values", Map("x", 5)))
    add(11, Map("op", "clear", "target", "*"))
    add(12, Map("op", "set", "values", Map("x", 6)))
    ops := b.Flush()[1]["ops"]
    AssertEq(ops.Length, 3)
    AssertEq(ops[2]["op"], "clear")
    AssertEq(ops[3]["values"]["x"], 6)
    ; log acumula ate 200
    loop 250
        add(12 + A_Index, Map("op", "log", "level", "info", "message", "m" A_Index, "ts", "t"))
    ops := b.Flush()[1]["ops"]
    AssertEq(ops.Length, 2)
    AssertEq(ops[1]["entries"].Length, 200)
    AssertEq(ops[2]["entries"].Length, 50)
    ; lacuna de seq pede resync
    add(263, Map("op", "set", "values", Map("x", 1)))
    add(270, Map("op", "set", "values", Map("x", 2)))
    d := b.Flush()[1]
    AssertTrue(d["resync"] == JSON.true)
    AssertEq(d["ops"].Length, 0)
    AssertEq(d["seq_from"], 263)
    AssertEq(d["seq_to"], 270)
    ; lacuna entre lotes
    add(271, Map("op", "set", "values", Map("x", 1)))
    AssertFalse(b.Flush()[1].Has("resync"))
    add(300, Map("op", "set", "values", Map("x", 1)))
    AssertTrue(b.Flush()[1]["resync"] == JSON.true, "seq_from diferente do ultimo + 1")
    ; mais de 500 linhas alteradas
    rows := []
    loop 300
        rows.Push(Map("k", "a" A_Index))
    add(301, Map("op", "rows", "table", "t", "key", "k", "rows", rows, "remove", []))
    rows2 := []
    loop 300
        rows2.Push(Map("k", "b" A_Index))
    add(302, Map("op", "rows", "table", "t", "key", "k", "rows", rows2, "remove", []))
    AssertTrue(b.Flush()[1]["resync"] == JSON.true, "mais de 500 linhas")
    ; mais de 1 MB
    add(303, Map("op", "set", "values", Map("x", Format("{:600000}", "q"))))
    add(304, Map("op", "set", "values", Map("y", Format("{:600000}", "q"))))
    AssertTrue(b.Flush()[1]["resync"] == JSON.true, "mais de 1 MB")
    ; execucao nova comeca do zero
    b.Add(Map("bot_id", "b1", "execution_id", 2, "seq", 1, "op", Map("op", "set", "values", Map("x", 1))))
    AssertFalse(b.Flush()[1].Has("resync"))
}

PanelBridgeEvent() {
    env := BridgeEnv()
    env.ctx.panels.pub := env.bridge
    env.ctx.panels.Begin("bx", 3, PanelEnv.Schema())
    env.ctx.panels.Handle("bx", 3, Protocol.Parse('ORCH_UI {"op":"status","state":"running","message":"Oi"}'))
    env.ctx.panels.Handle("bx", 3, Protocol.Parse('ORCH_UI {"op":"set","values":{"total":1}}'))
    env.ctx.panels.Handle("bx", 3, Protocol.Parse('ORCH_UI {"op":"set","values":{"total":2}}'))
    AssertEq(env.sent.Length, 0, "ainda no lote de ~300 ms")
    AssertTrue(WaitFor(() => env.sent.Length >= 1, 2000))
    ev := env.sent[1]
    AssertEq(ev["kind"], "event")
    AssertEq(ev["type"], "panel")
    d := ev["data"]
    AssertEq(d["bot_id"], "bx")
    AssertEq(d["execution_id"], 3)
    AssertEq(d["seq_from"], 1)
    AssertEq(d["seq_to"], env.ctx.panels.Snapshot("bx")["seq"])
    found := 0
    for op in d["ops"] {
        if (op["op"] = "set") {
            found += 1
            AssertEq(op["values"]["total"], 2)
        }
    }
    AssertEq(found, 1)
    ; evento de outro tipo leva o lote pendente na frente (ordem)
    env.ctx.panels.Handle("bx", 3, Protocol.Parse('ORCH_UI {"op":"set","values":{"total":3}}'))
    env.bridge.Publish("execution", Map("id", 3))
    n := env.sent.Length
    AssertEq(env.sent[n - 1]["type"], "panel")
    AssertEq(env.sent[n]["type"], "execution")
    env.Close()
}

; ------------------------------------------------------------------ rotas

PanelRoutesSnapshot() {
    env := RouterEnv()
    AssertEq(env.Call("GET", "/api/bots/b1/panel")["status"], 404)
    AssertEq(env.Call("DELETE", "/api/bots/b1/panel")["status"], 404)
    env.ctx.panels.Begin("b1", 7, PanelEnv.Schema())
    env.ctx.panels.Handle("b1", 7, Protocol.Parse('ORCH_UI {"op":"status","state":"running","message":"Enviando"}'))
    res := env.Call("GET", "/api/bots/b1/panel")
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["bot_id"], "b1")
    AssertEq(res["body"]["execution_id"], 7)
    AssertEq(res["body"]["session"], "running")
    AssertEq(res["body"]["status"]["message"], "Enviando")
    res := env.Call("DELETE", "/api/bots/b1/panel")
    AssertEq(res["status"], 409, "sessao ainda rodando")
    AssertTrue(env.ctx.panels.Has("b1"))
    env.ctx.panels.End("b1", 7, "success")
    AssertEq(env.Call("GET", "/api/bots/b1/panel")["body"]["session"], "ended", "foto continua apos o fim")
    AssertEq(env.Call("DELETE", "/api/bots/b1/panel")["status"], 200)
    AssertFalse(env.ctx.panels.Has("b1"))
    AssertEq(env.Call("GET", "/api/bots/b1/panel")["status"], 404)
    env.Close()
}

PanelRoutesPrompt() {
    env := RouterEnv()
    sent := []
    env.ctx.panelSend := (botId, cmd, args) => TestPush(sent, [botId, cmd, args])
    path := "/api/bots/b1/prompts/p1"
    AssertEq(env.Call("POST", path, "", Map("answer", true))["status"], 404, "sem painel")
    env.ctx.panels.Begin("b1", 1, PanelEnv.Schema())
    env.ctx.panels.Handle("b1", 1, Protocol.Parse('ORCH_UI {"op":"status","state":"running"}'))
    env.ctx.panels.Handle("b1", 1, Protocol.Parse('ORCH_PROMPT {"id":"p1","kind":"confirm","title":"T","message":"M"}'))
    AssertEq(env.Call("POST", path, "", "x")["status"], 400)
    AssertEq(env.Call("POST", path, "", Map("answer", "sim"))["status"], 400)
    AssertEq(env.Call("POST", path, "", Map("answer", true, "extra", 1))["status"], 400)
    AssertEq(env.Call("POST", "/api/bots/b1/prompts/nada", "", Map("answer", true))["status"], 404)
    env.ctx.panelSend := 0
    AssertEq(env.Call("POST", path, "", Map("answer", true))["status"], 503, "sem emissor de comandos")
    AssertEq(env.ctx.panels.Snapshot("b1")["prompts"].Length, 1, "pergunta continua pendente")
    env.ctx.panelSend := (botId, cmd, args) => false
    AssertEq(env.Call("POST", path, "", Map("answer", true))["status"], 503, "fila cheia")
    env.ctx.panelSend := (botId, cmd, args) => TestPush(sent, [botId, cmd, args])
    res := env.Call("POST", path, "", Map("answer", true))
    AssertEq(res["status"], 200)
    AssertEq(sent.Length, 1)
    AssertEq(sent[1][1], "b1")
    AssertEq(sent[1][2], "prompt_reply")
    AssertEq(sent[1][3]["prompt_id"], "p1")
    AssertTrue(sent[1][3]["answer"] == JSON.true)
    AssertEq(env.ctx.panels.Snapshot("b1")["prompts"].Length, 0)
    AssertEq(env.Call("POST", path, "", Map("answer", true))["status"], 404, "ja respondida")
    env.ctx.panels.Handle("b1", 1, Protocol.Parse('ORCH_PROMPT {"id":"p2","kind":"confirm","title":"T","message":"M"}'))
    env.ctx.panels.End("b1", 1, "success")
    AssertEq(env.Call("POST", "/api/bots/b1/prompts/p2", "", Map("answer", false))["status"], 409, "bot nao esta rodando")
    env.Close()
}

; ------------------------------------------------------------------ privacidade

PanelLeak() {
    env := BridgeEnv()
    env.ctx.panels.pub := env.bridge
    env.ctx.Logf := (t) => AppLog.Append(env.ctx.cfg.DataDir, t, Tempo.Epoch())
    email := "maria.silva@example.com"
    cpf := "123.456.789-09"
    phone := "(11) 99999-1234"
    lines := 'ORCH_UI {"op":"status","state":"running","message":"Enviando para ' email '","current":"CPF ' cpf '"}`n'
    lines .= 'ORCH_UI {"op":"set","values":{"dica":"Ligar para ' phone '"}}`n'
    lines .= 'ORCH_UI {"op":"rows","table":"fila","rows":[{"ficha":"2026001","nome":"Maria Silva","email":"' email '","cpf":"' cpf '","tel":"' phone '"}]}`n'
    lines .= 'ORCH_UI {"op":"log","level":"info","message":"Enviado para ' email '"}`n'
    lines .= 'ORCH_RESULT {"op":"begin","id":"lote-1","title":"Lote","columns":[{"id":"nome","label":"Nome"},{"id":"cpf","label":"CPF"},{"id":"tel","label":"Tel"}],"rows":[["Maria","' cpf '","' phone '"]],"end":true,"summary":"1 de ' email '"}`n'
    lines .= 'ORCH_PROMPT {"id":"p1","kind":"confirm","title":"Confirmar","message":"Enviar para ' email ' (CPF ' cpf ')?"}`n'
    lines .= 'ORCH_LOG INFO sem dado pessoal`n'
    schema := Map("widgets", [Map("id", "dica", "type", "text"),
        Map("id", "fila", "type", "table", "key", "ficha", "max_rows", 10,
            "columns", [Map("id", "ficha"), Map("id", "nome"), Map("id", "email"), Map("id", "cpf"), Map("id", "tel")])])
    env.AddBot("leak", 'FileAppend(FileRead(A_ScriptDir "\lines.txt", "UTF-8"), "*", "UTF-8-RAW")')
    WriteText(env.root "\bots\leak\lines.txt", lines)
    env.ctx.catalog.Lookup("leak")["ui"] := schema
    env.ctx.runner.Start("leak")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("leak"), 20000), "bot terminou")
    snap := Jsn.Dump(env.ctx.panels.Snapshot("leak"))
    for needle in [email, cpf, phone]
        AssertContains(snap, needle, "foto do painel tem o dado real")
    AssertTrue(WaitFor(() => env.sent.Length > 0, 2000))
    WaitFor(() => false, 500)
    events := Jsn.Dump(env.sent)
    for needle in [email, cpf, phone]
        AssertContains(events, needle, "evento panel tem o dado real")
    AssertEq(env.ctx.panels.Snapshot("leak")["session"], "ended")
    ; nada do dado real no registro
    others := ""
    for l in env.ctx.store.Logs(Map("bot", "leak", "limit", 2000))
        others .= Jsn.Dump(l) "`n"
    others .= Jsn.Dump(env.ctx.store.LastExecution("leak")) Jsn.Dump(env.ctx.store.BotState("leak")) Jsn.Dump(env.ctx.store.Alerts())
    env.ctx.Log("diagnostico do teste")
    for needle in [email, cpf, phone, "maria.silva", "99999-1234", "456.789-09", "Maria Silva", "Enviando para", "Ligar para", "Enviar para", "[email]", "[cpf]"]
        AssertNotContains(others, needle, "registro (nem em versao mascarada)")
    AssertContains(others, "sem dado pessoal", "log normal continua gravado")
    env.Close()
    found := ""
    loop files env.root "\data\*", "FR" {
        try text := FileRead(A_LoopFilePath, "UTF-8")
        catch
            continue
        for needle in [email, cpf, phone, "maria.silva", "99999-1234", "456.789-09", "Maria Silva", "Enviando para", "Ligar para", "[email]"] {
            if InStr(text, needle)
                found .= A_LoopFileName " "
        }
    }
    AssertEq(found, "", "nenhum arquivo em data\ tem o dado real")
    AssertTrue(FileExist(env.root "\data\orchestrator-*.log") != "", "applog foi gravado")
}

PanelInvalidLine() {
    env := RouterEnv()
    text := 'ORCH_UI {"op":"zzz","senha":"hunter2 joao@x.com"}`nORCH_UI {"op":"yyy","senha":"hunter2"}`nORCH_UI {quebrado hunter2`nORCH_PROMPT texto solto joao@x.com`nORCH_LOG INFO fim`n'
    env.AddBot("inv", 'FileAppend(FileRead(A_ScriptDir "\lines.txt", "UTF-8"), "*", "UTF-8-RAW")')
    WriteText(env.root "\bots\inv\lines.txt", text)
    env.ctx.catalog.Lookup("inv")["ui"] := PanelEnv.Schema()
    env.ctx.runner.Start("inv")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("inv"), 20000))
    logs := ""
    for l in env.ctx.store.Logs(Map("bot", "inv", "limit", 2000))
        logs .= l["level"] "|" l["message"] "`n"
    AssertNotContains(logs, "hunter2")
    AssertNotContains(logs, "joao")
    AssertNotContains(logs, "quebrado")
    AssertContains(logs, "ORCH_UI inválido: operação desconhecida")
    AssertEq(StrSplit(logs, "ORCH_UI inválido").Length, 2, "aviso de ORCH_UI so uma vez")
    AssertContains(logs, "ORCH_PROMPT inválido")
    AssertContains(logs, "INFO|fim")
    env.Close()
}

Test("painel: bot descoberto com ui roda, painel recebe os dados e panel_open aparece", PanelIntegration)

PanelIntegration() {
    env := RouterEnv()
    botJson := '{"id":"exp","name":"Exemplo","entry":"bot.ahk","type":"ahk","ui":{"idle_timeout_minutes":30,'
        . '"actions":[{"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"]}],"toolbar":["iniciar"],'
        . '"widgets":[{"id":"estado","type":"status"},'
        . '{"id":"resumo","type":"stats","items":[{"id":"total","label":"Total"},{"id":"falhas","label":"Falhas","tone":"error"}]},'
        . '{"id":"progresso","type":"progress","label":"Andamento"},{"id":"dica","type":"text","label":"Dica"},'
        . '{"id":"fila","type":"table","label":"Itens","key":"codigo","max_rows":2,"columns":[{"id":"codigo","label":"Codigo"},{"id":"nome","label":"Nome"}]},'
        . '{"id":"log","type":"log","max_lines":50}],"results":{"label":"Ver resultados"}}}'
    lines := 'ORCH_UI {"op":"status","state":"running","message":"Rodando"}`n'
    lines .= 'ORCH_UI {"op":"set","values":{"total":3,"falhas":1,"dica":"oi","progresso":{"current":1,"total":3}}}`n'
    lines .= 'ORCH_UI {"op":"rows","table":"fila","rows":[{"codigo":"A","nome":"x"},{"codigo":"B","nome":"y"},{"codigo":"C","nome":"z"}]}`n'
    lines .= 'ORCH_UI {"op":"log","level":"info","message":"ok"}`n'
    lines .= 'ORCH_RESULT {"op":"begin","id":"r1","title":"R","columns":[{"id":"a","label":"A"}],"rows":[["1"]],"end":true,"summary":"1"}`n'
    env.AddBot("exp", 'FileAppend(FileRead(A_ScriptDir "\lines.txt", "UTF-8"), "*", "UTF-8-RAW")', botJson)
    WriteText(env.root "\bots\exp\lines.txt", lines)
    b := env.Call("GET", "/api/bots")["body"][1]
    AssertTrue(b["ui_error"] == JSON.null, "esquema valido")
    AssertEq(b["panel_open"] == JSON.false, true)
    env.ctx.runner.Start("exp")
    AssertTrue(WaitFor(() => !env.ctx.runner.runs.Has("exp"), 20000))
    s := env.Call("GET", "/api/bots/exp/panel")
    AssertEq(s["status"], 200)
    s := s["body"]
    AssertEq(s["state"], "running")
    AssertEq(s["values"]["total"], 3)
    AssertEq(s["values"]["progresso"]["current"], 1)
    AssertEq(s["values"]["dica"], "oi")
    AssertEq(s["tables"]["fila"]["rows"].Length, 2, "max_rows do esquema normalizado")
    AssertEq(s["limits"].Length, 1)
    AssertEq(s["log"].Length, 1)
    AssertEq(s["results"][1]["rows"].Length, 1)
    AssertEq(env.Call("GET", "/api/bots")["body"][1]["panel_open"] == JSON.true, true)
    env.Close()
}

Test("painel: custo conservador, contabilidade equilibrada e dados compostos reconstruidos", PanelAccounting)
Test("painel: ids vistos limitados, auto-recusa limitada e eviccao avisa a UI", PanelCaps)
Test("painel: Watch escala shutdown ignorado e apaga painel preso", PanelEscalate)
Test("painel: lote do evento com excesso de operacoes e reentrada", PanelBatcherCaps)
Test("painel: aninhamento profundo e ACK booleano", PanelDeepAndAck)

PanelAccounting() {
    ui := PanelEnv.Schema()
    ui["widgets"][5]["max_rows"] := 1000
    env := PanelEnv(ui)
    rows := ""
    loop 100
        rows .= (A_Index > 1 ? "," : "") '{"ficha":"' A_Index '","nome":"a","status":"b"}'
    env.Line('ORCH_UI {"op":"rows","table":"fila","rows":[' rows ']}')
    AssertTrue(env.ps.Total() >= 100 * 300, "custo conservador por linha pequena: " env.ps.Total())
    env.Line('ORCH_UI {"op":"clear","target":"fila"}')
    AssertEq(env.ps.Total(), 0, "clear devolve tudo")
    env.Line('ORCH_UI {"op":"set","values":{"total":1,"dica":"abc","progresso":{"current":1,"total":2,"lixo":"x"}}}')
    env.Line('ORCH_UI {"op":"set","values":{"dica":"abcdef"}}')
    AssertFalse(env.Snap()["values"]["progresso"].Has("lixo"), "progress reconstruido so com chaves conhecidas")
    env.Line('ORCH_UI {"op":"log","level":"info","message":"x"}')
    env.Line('ORCH_UI {"op":"clear","target":"*"}')
    AssertEq(env.ps.Total(), 0, "clear * equilibra valores, tabelas e log")
    env.Line('ORCH_UI {"op":"set","values":{"total":1}}')
    env.Line('ORCH_RESULT {"op":"begin","id":"r","title":"T","columns":[{"id":"a","label":"A","x":1}],"rows":[["1"],["2"]],"end":true,"summary":"s"}')
    AssertFalse(env.Snap()["results"][1]["columns"][1].Has("x"), "colunas reconstruidas")
    env.ps.End("b1", 1, "success")
    AssertEq(env.ps.Delete("b1"), "ok")
    AssertEq(env.ps.Total(), 0, "apagar o painel devolve tudo")
    ; resumo cobrado e devolvido pela mesma regra: eviccao de resultado igual nao muda o total
    env5 := PanelEnv()
    loop 21 {
        env5.Line('ORCH_RESULT {"op":"begin","id":"r' Format("{:02}", A_Index) '","title":"T","columns":[{"id":"a","label":"A"}],"end":true,"summary":"resumo-0123456789"}')
        if (A_Index = 20)
            t20 := env5.ps.Total()
    }
    AssertEq(env5.ps.Total(), t20, "eviccao devolve o resumo cobrado")
}

PanelCaps() {
    env := PanelEnv()
    loop 1000
        env.Line('ORCH_RESULT {"op":"begin","id":"r' A_Index '","title":"T","columns":[{"id":"a","label":"A"}],"end":true}')
    AssertEq(env.Line('ORCH_RESULT {"op":"begin","id":"novo","title":"T","columns":[{"id":"a","label":"A"}]}'), "resultados demais na execução")
    removed := 0
    for e in env.pub.events {
        if (e[2]["op"]["op"] = "result_removed")
            removed += 1
    }
    AssertEq(removed, 980, "cada eviccao avisa a UI")
    env2 := PanelEnv()
    loop 12
        env2.Line('ORCH_PROMPT {"id":"q' A_Index '","kind":"confirm","title":"T","message":"M"}')
    AssertEq(env2.sent.Length, MaxAutoDeclinesForTest(), "auto-recusas limitadas")
    env3 := PanelEnv()
    env3.ps.MaxResultRows := 2
    env3.Line('ORCH_RESULT {"op":"begin","id":"g","title":"T","columns":[{"id":"a","label":"A"}]}')
    env3.Line('ORCH_RESULT {"op":"rows","id":"g","rows":[["1"],["2"],["3"]]}')
    AssertTrue(env3.Snap()["results"][1]["truncated"] == JSON.true, "linhas descartadas marcam truncated")
}

MaxAutoDeclinesForTest() => 8

PanelEscalate() {
    env := PanelEnv()
    killed := []
    env.ps.Kill := (botId) => TestPush(killed, botId)
    env.Line('ORCH_UI {"op":"status","state":"idle"}')
    env.t += 6 * 60
    env.ps.Watch()
    AssertEq(env.sent.Length, 1)
    env.t += 30
    env.ps.Watch()
    AssertEq(killed.Length, 0, "ainda dentro da tolerancia")
    env.t += 40
    env.ps.Watch()
    AssertEq(killed.Length, 1, "shutdown ignorado: forca o encerramento")
    env.ps.Watch()
    AssertEq(killed.Length, 1, "uma vez so")
    env.t += 24 * 3600 + 400
    env.ps.Watch()
    AssertFalse(env.ps.Has("b1"), "24 h: o painel some mesmo preso")
    AssertEq(env.ps.Total(), 0)
    ui := PanelEnv.Schema()
    ui["idle_timeout_minutes"] := 0
    env2 := PanelEnv(ui)
    env2.Line('ORCH_UI {"op":"status","state":"idle"}')
    env2.ps.Watch()
    AssertEq(env2.sent.Length, 0, "timeout 0 e ajustado para o minimo de 5 min")
    env2.t += 6 * 60
    env2.ps.Watch()
    AssertEq(env2.sent.Length, 1)
}

PanelBatcherCaps() {
    b := PanelBatcher()
    loop PanelBatcher.MaxItems + 10
        b.Add(Map("bot_id", "b1", "execution_id", 1, "seq", A_Index, "op", Map("op", "set", "values", Map("x", A_Index))))
    d := b.Flush()[1]
    AssertTrue(d["resync"] == JSON.true)
    AssertEq(d["seq_to"], PanelBatcher.MaxItems + 10)
    b.Add(Map("bot_id", "b1", "execution_id", 1, "seq", PanelBatcher.MaxItems + 11, "op", Map("op", "set", "values", Map("x", 1))))
    AssertFalse(b.Flush()[1].Has("resync"), "seguinte volta ao normal")
    b.flushing := true
    AssertEq(b.Flush().Length, 0, "chamada aninhada nao reentra")
    b.flushing := false
    b.MarkLost()
    b.Add(Map("bot_id", "b1", "execution_id", 1, "seq", PanelBatcher.MaxItems + 12, "op", Map("op", "set", "values", Map("x", 1))))
    AssertTrue(b.Flush()[1]["resync"] == JSON.true, "apos falha, resync")
}

PanelDeepAndAck() {
    env := PanelEnv()
    deep := ""
    loop 70
        deep .= '{"a":'
    deep .= "1"
    loop 70
        deep .= "}"
    AssertEq(Protocol.Parse("ORCH_UI " deep)["kind"], "panelInvalid")
    AssertEq(Protocol.Parse('ORCH_UI {"op":"status","state":"idle","message":"{{{{[[[["}')["kind"], "panel", "chaves dentro de texto nao contam")
    got := []
    env.ps.ExpectAck("b1", 1, (a) => TestPush(got, a))
    env.Line('ORCH_ACK {"id":1,"ok":true}')
    AssertTrue(got[1]["ok"])
    env.ps.ExpectAck("b1", 2, (a) => TestPush(got, a))
    env.Line('ORCH_ACK {"id":2,"ok":false}')
    AssertFalse(got[2]["ok"])
}
