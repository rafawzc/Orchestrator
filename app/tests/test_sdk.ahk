#Requires AutoHotkey v2.0
; Testes do SDK v2 (bots\_sdk): JSON, divisao de linhas do stdin, fragmentacao de
; resultados, despacho de comandos e ACK. Sem pipes reais: a saida e capturada por
; OrchPanelState.Sink e as linhas de entrada vem de OrchHandleLine.

#Include "%A_LineFile%\..\..\..\bots\_sdk\orchestrator_sdk.ahk"

; ---- ajudantes ----

SdkReset() {
    OrchPanelReset()
    SdkCapture.Lines := []
    OrchPanelState.Sink := (line) => SdkCapture.Lines.Push(line)
    OrchPanelState.ExitFn := (*) => SdkCapture.Exited += 1
    SdkCapture.Exited := 0
}

class SdkCapture {
    static Lines := []
    static Exited := 0
}

SdkBytes(text) {
    buf := Buffer(StrPut(text, "UTF-8") - 1)
    StrPut(text, buf, "UTF-8")
    return buf
}

SdkJsonOf(line, prefix) {
    return OrchJsonParse(SubStr(line, StrLen(prefix) + 2))
}

SdkByteLen(text) {
    return StrPut(text, "UTF-8") - 1
}

; ---- JSON ----

SdkT1() {
    original := "Olá `"mundo`" \ barra`n`ttab `r " . Chr(1) . Chr(31) . " ação ✓ 😀"
    dumped := JsonDump(Map("t", original, "n", 12, "a", [1, "x", Map("k", "v")]))
    back := OrchJsonParse(dumped)
    AssertEq(back["t"], original)
    AssertEq(back["n"], 12)
    AssertEq(back["a"][2], "x")
    AssertEq(back["a"][3]["k"], "v")
    AssertNotContains(dumped, "`n")
    AssertContains(dumped, "\u0001")
}

SdkT2() {
    v := OrchJsonParse('{"a":true,"b":false,"c":null,"d":-1.5e2,"e":"\u00e1\ud83d\ude00\/","f":[],"g":{}}')
    AssertEq(v["a"], 1)
    AssertEq(v["b"], 0)
    AssertEq(v["c"], "")
    AssertEq(v["d"], -150)
    AssertEq(v["e"], "á😀/")
    AssertEq(v["f"].Length, 0)
    AssertEq(v["g"].Count, 0)
}

SdkT3() {
    for bad in ['', 'abc', '{"a":', '{"a":1,}', '{"a" 1}', '[1,2', '{"a":"x}', '{"a":1} lixo'] {
        threw := false
        try {
            OrchJsonParse(bad)
        } catch {
            threw := true
        }
        AssertTrue(threw, "deveria falhar: " bad)
    }
}

; ---- buffer de linhas do stdin ----

SdkT4() {
    lb := OrchLineBuffer()
    b := SdkBytes('{"a":1}`n{"b":2}`n{"c"')
    lines := lb.Feed(b, b.Size)
    AssertEq(lines.Length, 2)
    AssertEq(lines[1], '{"a":1}')
    b2 := SdkBytes(':3}`r`n')
    lines := lb.Feed(b2, b2.Size)
    AssertEq(lines.Length, 1)
    AssertEq(lines[1], '{"c":3}')
}

SdkT5() {
    lb := OrchLineBuffer()
    full := SdkBytes("ação ✓`n")
    cut := 3  ; no meio do 'ç' (2 bytes)
    first := Buffer(cut)
    DllCall("RtlMoveMemory", "Ptr", first, "Ptr", full, "UPtr", cut)
    rest := Buffer(full.Size - cut)
    DllCall("RtlMoveMemory", "Ptr", rest, "Ptr", full.Ptr + cut, "UPtr", rest.Size)
    AssertEq(lb.Feed(first, first.Size).Length, 0)
    lines := lb.Feed(rest, rest.Size)
    AssertEq(lines.Length, 1)
    AssertEq(lines[1], "ação ✓")
}

SdkT6() {
    lb := OrchLineBuffer()
    b := SdkBytes("`n`n{}`n")
    AssertEq(lb.Feed(b, b.Size).Length, 1)
    big := Buffer(OrchLineBuffer.MaxBytes + 10, 0x41)
    AssertEq(lb.Feed(big, big.Size).Length, 0)
    AssertEq(lb.Pending, 0)
    tail := SdkBytes("resto da linha gigante`n{}`n")
    lines := lb.Feed(tail, tail.Size)
    AssertEq(lines.Length, 1, "descarta ate a quebra e volta a ler")
    ok := SdkBytes("{}`n")
    AssertEq(lb.Feed(ok, ok.Size).Length, 1)
}

; ---- ORCH_RESULT ----

SdkT7() {
    cols := [Map("id", "contrato", "label", "Contrato"), Map("id", "status", "label", "Status")]
    lines := OrchResultLines("lote-1", "Lote 1", cols, [["4410", "Aberto"], ["4411", 7]], "2 achados", "status")
    AssertEq(lines.Length, 3)
    begin := SdkJsonOf(lines[1], "ORCH_RESULT")
    AssertEq(begin["op"], "begin")
    AssertEq(begin["id"], "lote-1")
    AssertEq(begin["status_column"], "status")
    AssertEq(begin["columns"][2]["label"], "Status")
    rows := SdkJsonOf(lines[2], "ORCH_RESULT")
    AssertEq(rows["op"], "rows")
    AssertEq(rows["rows"][2][2], 7)
    fim := SdkJsonOf(lines[3], "ORCH_RESULT")
    AssertEq(fim["op"], "end")
    AssertEq(fim["summary"], "2 achados")
}

SdkT8() {
    cols := [Map("id", "a", "label", "A")]
    rows := []
    Loop 3000
        rows.Push([Format("linha {:05} ", A_Index) . "ação-ação-ação-ação-ação"])
    lines := OrchResultLines("grande", "Grande", cols, rows)
    AssertTrue(lines.Length > 3, "deveria ter varias partes de rows")
    total := 0
    for line in lines {
        AssertTrue(SdkByteLen(line) <= OrchPanelState.ResultChunkBytes + 40, "linha grande demais")
        parsed := SdkJsonOf(line, "ORCH_RESULT")
        if (parsed["op"] = "rows")
            total += parsed["rows"].Length
    }
    AssertEq(total, 3000)
}

SdkT9() {
    cols := [Map("id", "a", "label", "A")]
    lines := OrchResultLines("c", "C", cols, [[Format("{:3000}", "x")]])
    parsed := SdkJsonOf(lines[2], "ORCH_RESULT")
    AssertEq(StrLen(parsed["rows"][1][1]), 2000)
}

; ---- comandos e ACK ----

SdkT10() {
    AssertEq(OrchAckLine(7, true), 'ORCH_ACK {"id":7,"ok":true}')
    a := SdkJsonOf(OrchAckLine(7, true, Map("text", "Olá")), "ORCH_ACK")
    AssertEq(a["data"]["text"], "Olá")
    f := SdkJsonOf(OrchAckLine(8, false, "", "Já está rodando."), "ORCH_ACK")
    AssertEq(f["ok"], 0)
    AssertEq(f["error"], "Já está rodando.")
    AssertContains(OrchAckLine(8, false, "", "x"), '"ok":false')
}

SdkT11() {
    SdkReset()
    got := Map()
    OrchOnAction("iniciar", (args) => (got["data"] := args["data"], ""))
    OrchHandleLine('{"cmd":"action","id":1,"name":"iniciar","args":{"data":"2026-12-18"}}')
    AssertEq(got["data"], "2026-12-18")
    AssertEq(SdkCapture.Lines.Length, 1)
    AssertEq(SdkCapture.Lines[1], 'ORCH_ACK {"id":1,"ok":true}')
}

SdkT12() {
    SdkReset()
    OrchOnAction("previa", (args) => Map("text", "pronto"))
    OrchOnAction("falha", (args) => Sdk_Throw())
    OrchHandleLine('{"cmd":"action","id":2,"name":"previa","args":{}}')
    OrchHandleLine('{"cmd":"action","id":3,"name":"falha","args":{}}')
    a := SdkJsonOf(SdkCapture.Lines[1], "ORCH_ACK")
    AssertEq(a["data"]["text"], "pronto")
    b := SdkJsonOf(SdkCapture.Lines[2], "ORCH_ACK")
    AssertEq(b["ok"], 0)
    AssertEq(b["error"], "recusado")
}

Sdk_Throw() {
    throw Error("recusado")
}

SdkT13() {
    SdkReset()
    OrchHandleLine('{"cmd":"action","id":4,"name":"nada","args":{}}')
    a := SdkJsonOf(SdkCapture.Lines[1], "ORCH_ACK")
    AssertEq(a["ok"], 0)
    AssertTrue(a["error"] != "")
    n := SdkCapture.Lines.Length
    OrchHandleLine("isto nao e json")
    OrchHandleLine('{"cmd":"xyz","id":5,"args":{}}')
    AssertEq(SdkCapture.Lines.Length, n + 2, "json invalido gera so um aviso; cmd desconhecido gera ack de erro")
    AssertContains(SdkCapture.Lines[n + 1], "ORCH_LOG WARN")
    AssertEq(SdkJsonOf(SdkCapture.Lines[n + 2], "ORCH_ACK")["ok"], 0)
}

SdkT14() {
    SdkReset()
    seen := Map()
    OrchOnConfig((values) => seen["cc"] := values["cc"])
    OrchHandleLine('{"cmd":"config","id":1,"args":{"values":{"cc":"x@exemplo.test","n":3}}}')
    AssertEq(seen["cc"], "x@exemplo.test")
    AssertEq(OrchConfig()["n"], 3)
    AssertEq(SdkCapture.Lines[1], 'ORCH_ACK {"id":1,"ok":true}')
}

SdkT15() {
    SdkReset()
    OrchOnConfig((values) => Sdk_Throw())
    OrchHandleLine('{"cmd":"config","id":1,"args":{"values":{"a":1}}}')
    a := SdkJsonOf(SdkCapture.Lines[1], "ORCH_ACK")
    AssertEq(a["ok"], 0)
    AssertEq(a["error"], "recusado")
    AssertEq(OrchConfig().Count, 0)
}

SdkT16() {
    SdkReset()
    OrchHandleLine('{"cmd":"ping","id":9,"args":{}}')
    AssertEq(SdkCapture.Lines[1], 'ORCH_ACK {"id":9,"ok":true}')
}

SdkT17() {
    SdkReset()
    reason := ""
    OrchOnShutdown((r) => reason := r)
    OrchHandleLine('{"cmd":"shutdown","id":10,"args":{"reason":"operador"}}')
    AssertEq(reason, "operador")
    AssertEq(SdkCapture.Exited, 1)
    AssertTrue(OrchPanelState.ShuttingDown)
}

; ---- ORCH_UI / confirm ----

SdkT18() {
    SdkReset()
    OrchUiStatus("running", "Pesquisando", "Contrato 1")
    OrchUiSet(Map("total", 3))
    OrchUiRows("fila", [Map("ficha", "1", "status", "ok")], ["0"])
    OrchUiLog("warn", "aviso")
    OrchUiClear("fila")
    ops := []
    for line in SdkCapture.Lines
        ops.Push(SdkJsonOf(line, "ORCH_UI")["op"])
    AssertEq(ops[1], "status")
    AssertEq(ops[2], "set")
    AssertEq(ops[3], "rows")
    AssertEq(ops[4], "log")
    AssertEq(ops[5], "clear")
    s := SdkJsonOf(SdkCapture.Lines[1], "ORCH_UI")
    AssertEq(s["state"], "running")
    AssertEq(s["current"], "Contrato 1")
    r := SdkJsonOf(SdkCapture.Lines[3], "ORCH_UI")
    AssertEq(r["remove"][1], "0")
    AssertEq(SdkJsonOf(SdkCapture.Lines[4], "ORCH_UI")["message"], "aviso")
}

SdkT19() {
    SdkReset()
    OrchUiLog("info", Format("{:70000}", "y"))
    for line in SdkCapture.Lines
        AssertTrue(SdkByteLen(line) < 65536, "linha acima de 64 KB")
}

SdkT20() {
    SdkReset()
    SetTimer(() => OrchHandleLine('{"cmd":"prompt_reply","id":3,"args":{"prompt_id":"p1","answer":true}}'), -150)
    AssertTrue(OrchConfirm("Titulo", "Mensagem?"))
    p := SdkJsonOf(SdkCapture.Lines[1], "ORCH_PROMPT")
    AssertEq(p["id"], "p1")
    AssertEq(p["kind"], "confirm")
    AssertEq(p["title"], "Titulo")
}

SdkT21() {
    SdkReset()
    SetTimer(() => OrchHandleLine('{"cmd":"prompt_reply","id":3,"args":{"prompt_id":"p1","answer":false}}'), -100)
    AssertFalse(OrchConfirm("T", "M"))
    AssertFalse(OrchConfirm("T", "M", 200))
    SetTimer(() => OrchHandleLine('{"cmd":"shutdown","id":4,"args":{"reason":"operador"}}'), -100)
    AssertFalse(OrchConfirm("T", "M"))
}


Test("sdk json: round-trip de unicode, controles e aspas", SdkT1)
Test("sdk json: parse de literais, numeros e escapes", SdkT2)
Test("sdk json: entrada invalida lanca erro", SdkT3)
Test("sdk linhas: separa linhas completas e guarda o resto", SdkT4)
Test("sdk linhas: caractere UTF-8 partido entre leituras", SdkT5)
Test("sdk linhas: ignora linhas vazias e descarta linha gigante sem quebra", SdkT6)
Test("sdk resultado: begin, rows e end com campos corretos", SdkT7)
Test("sdk resultado: divide em partes de ate 48 KB", SdkT8)
Test("sdk resultado: celula e cortada em 2000 caracteres e linha sem espaco e descartada", SdkT9)
Test("sdk ack: formato das linhas", SdkT10)
Test("sdk despacho: action chama handler e responde ack ok", SdkT11)
Test("sdk despacho: handler devolve Map vira data; erro vira ok false", SdkT12)
Test("sdk despacho: acao sem handler e comando invalido", SdkT13)
Test("sdk despacho: config guarda valores, chama handler e responde ack", SdkT14)
Test("sdk despacho: config recusada pelo handler nao vira estado ativo no ack", SdkT15)
Test("sdk despacho: ping responde ack", SdkT16)
Test("sdk despacho: shutdown chama handler e sai", SdkT17)
Test("sdk ui: linhas ORCH_UI com op correto", SdkT18)
Test("sdk ui: linha maior que 64 KB nunca e emitida", SdkT19)
Test("sdk confirm: devolve a resposta do operador", SdkT20)
Test("sdk confirm: recusa, tempo esgotado e shutdown devolvem false", SdkT21)

Test("sdk resultado: linha enorme multicoluna nao-ASCII cabe e avisa", SdkT_RowGrande)
SdkT_RowGrande() {
    SdkReset()
    cols := []
    row := []
    Loop 20 {
        cols.Push(Map("id", "c" A_Index, "label", Format("{:100}", "rotulo")))
        row.Push(StrReplace(Format("{:2000}", ""), " ", "ç"))
    }
    lines := OrchResultLines("big", "Big", cols, [row, ["ok"]])
    got := 0
    for line in lines {
        AssertTrue(SdkByteLen(line) <= OrchPanelState.ResultChunkBytes + 40, "linha grande demais")
        parsed := SdkJsonOf(line, "ORCH_RESULT")
        if (parsed["op"] = "rows")
            got += parsed["rows"].Length
        if (parsed["op"] = "begin")
            AssertTrue(StrLen(parsed["columns"][1]["label"]) <= 60, "rotulo cortado")
    }
    AssertEq(got, 2, "nenhuma linha some")
    AssertContains(SdkCapture.Lines[1], "ORCH_LOG WARN")
}

Test("sdk resultado: linha que nao e Array lanca erro", SdkT_RowInvalida)
SdkT_RowInvalida() {
    threw := false
    try {
        OrchResultLines("x", "X", [Map("id", "a", "label", "A")], ["texto"])
    } catch {
        threw := true
    }
    AssertTrue(threw)
}

Test("sdk shutdown: stdout quebrado nao impede a saida", SdkT_ShutdownSinkQuebrado)
SdkT_ShutdownSinkQuebrado() {
    SdkReset()
    OrchPanelState.Sink := (line) => Sdk_Throw()
    OrchHandleLine('{"cmd":"shutdown","id":1,"args":{}}')
    AssertEq(SdkCapture.Exited, 1)
}

Test("sdk tick: falha de stdout nao lanca", SdkT_TickSeguro)
SdkT_TickSeguro() {
    SdkReset()
    OrchPanelState.Sink := (line) => Sdk_Throw()
    OrchPanelState.LastBeat := 0
    OrchPanelTick()
    Critical "Off"
    AssertTrue(true)
}

Test("sdk json: inteiro que estoura int64 vira Float; infinito e erro", SdkT_JsonNumeros)
SdkT_JsonNumeros() {
    v := OrchJsonParse("[99999999999999999999, 9223372036854775807]")
    AssertTrue(v[1] > 9.9e19, "nao pode dar a volta")
    AssertEq(v[2], 9223372036854775807)
    threw := false
    try {
        OrchJsonParse("[1e999]")
    } catch {
        threw := true
    }
    AssertTrue(threw)
}

Test("sdk comandos: id nao inteiro vira 0; prompt_reply sem pergunta e ignorado", SdkT_IdEReply)
SdkT_IdEReply() {
    SdkReset()
    OrchHandleLine('{"cmd":"ping","id":"abc","args":{}}')
    AssertEq(SdkJsonOf(SdkCapture.Lines[1], "ORCH_ACK")["id"], 0)
    OrchHandleLine('{"cmd":"prompt_reply","id":1,"args":{"prompt_id":"p9","answer":true}}')
    AssertEq(OrchPanelState.Replies.Count, 0)
}

Test("sdk confirm: so true literal confirma", SdkT_ConfirmEstrito)
SdkT_ConfirmEstrito() {
    SdkReset()
    SetTimer(() => OrchHandleLine('{"cmd":"prompt_reply","id":3,"args":{"prompt_id":"p1","answer":"sim"}}'), -100)
    AssertFalse(OrchConfirm("T", "M"))
}

Test("sdk log: nivel fora da lista vira INFO e controles viram espaco", SdkT_LogSaneado)
SdkT_LogSaneado() {
    SdkReset()
    OrchLog("FATAL`nX", "a" Chr(1) "b" Chr(27) "c`td")
    AssertEq(SdkCapture.Lines[1], "ORCH_LOG INFO a b c d")
}
