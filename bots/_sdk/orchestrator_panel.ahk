; ============================================================================
; orchestrator_panel.ahk - SDK v2 (protocolo 2): bot dentro do painel do
; orquestrador. Incluido por orchestrator_sdk.ahk. Contrato:
; app\docs\BOT-PANEL.md
;
; USO MINIMO
;   OrchOnConfig((valores) => ...)            ; opcional (bot com "settings")
;   OrchOnAction("iniciar", Iniciar)          ; devolve "" ou Map (vira data) ou lanca Error
;   OrchOnShutdown(() => ...)                 ; opcional, limpeza (5 s)
;   OrchPanelStart()                          ; liga stdin + heartbeat, manda status idle
;
; REGRAS
;   - O handler roda dentro do leitor do stdin (Critical): deve ser curto.
;     Trabalho longo: valide, chame OrchDefer(fn) e retorne. O ACK sai quando
;     o handler retorna ("aceito", nao "terminado").
;   - OrchConfirm so pode ser chamado fora do handler (ex.: dentro de OrchDefer).
;   - Dado do painel (OrchUi*, OrchResult, OrchConfirm) e dado real mostrado
;     so na tela; nao repita em OrchLog/OrchInfo, que sao mascarados e gravados.
;   - Sem stdin em pipe (bot rodado fora do orquestrador): nenhum comando chega
;     e nada falha.
; ============================================================================

class OrchPanelState {
    static Sink := ""                 ; testes: recebe cada linha em vez do stdout
    static ExitFn := (*) => ExitApp()
    static Actions := Map()
    static ConfigHandler := ""
    static ShutdownHandler := ""
    static Values := Map()
    static Replies := Map()
    static Pending := Map()
    static Warned := Map()
    static PromptSeq := 0
    static ShuttingDown := false
    static PipeClosed := false
    static DoneSent := false
    static Started := false
    static Stdin := 0
    static LastBeat := 0
    static Reader := ""
    static TickMs := 100
    static HeartbeatMs := 30000
    static MaxLineBytes := 64000      ; folga sob o limite de 64 KB do host
    static ResultChunkBytes := 48000  ; limite de cada parte de ORCH_RESULT rows
    static MaxCellChars := 2000
    static MaxReadBytes := 65536
    static MaxPumpRounds := 16
}

; Volta ao estado inicial (usado pelos testes).
OrchPanelReset() {
    OrchPanelState.Sink := ""
    OrchPanelState.ExitFn := (*) => ExitApp()
    OrchPanelState.Actions := Map()
    OrchPanelState.ConfigHandler := ""
    OrchPanelState.ShutdownHandler := ""
    OrchPanelState.Values := Map()
    OrchPanelState.Replies := Map()
    OrchPanelState.Pending := Map()
    OrchPanelState.Warned := Map()
    OrchPanelState.PromptSeq := 0
    OrchPanelState.ShuttingDown := false
    OrchPanelState.PipeClosed := false
    OrchPanelState.DoneSent := false
    OrchPanelState.Reader := OrchLineBuffer()
}

; ---------------------------------------------------------------- registro

OrchOnAction(name, fn) {
    OrchPanelState.Actions[name] := fn
}

OrchOnCommand(name, fn) {
    OrchOnAction(name, fn)
}

OrchOnConfig(fn) {
    OrchPanelState.ConfigHandler := fn
}

OrchOnShutdown(fn) {
    OrchPanelState.ShutdownHandler := fn
}

; Ultima configuracao aceita (Map; vazio antes do primeiro cmd:"config").
OrchConfig() {
    return OrchPanelState.Values
}

; Agenda trabalho longo para depois do ACK. Erro vira status "error" no painel.
OrchDefer(fn) {
    SetTimer(OrchRunDeferred.Bind(fn), -10)
}

OrchRunDeferred(fn) {
    try {
        fn()
    } catch as err {
        OrchUiLog("error", "Falha no bot: " . err.Message)
        OrchUiStatus("error", "Falha no bot: " . err.Message)
    }
}

; ---------------------------------------------------------------- saida

; Emite "PREFIXO json" respeitando o limite de linha. Linha grande demais e
; descartada com um aviso fixo (sem o conteudo).
OrchPanelEmit(prefix, payload) {
    line := prefix . " " . JsonDump(payload)
    if (OrchByteLen(line) > OrchPanelState.MaxLineBytes) {
        OrchPanelWarnOnce(prefix, prefix . ": linha acima de 64 KB descartada")
        return false
    }
    OrchEmit(line)
    return true
}

OrchPanelWarnOnce(key, message) {
    if OrchPanelState.Warned.Has(key)
        return
    OrchPanelState.Warned[key] := true
    OrchWarn(message)
}

OrchByteLen(text) {
    return StrPut(text, "UTF-8") - 1
}

OrchClip(text, maxChars) {
    text := String(text)
    return (StrLen(text) > maxChars) ? SubStr(text, 1, maxChars) : text
}

; Linha ORCH_ACK: id inteiro, ok booleano, data (Map) e error (texto) opcionais.
OrchAckLine(id, ok, data := "", err := "") {
    ack := Map("id", id, "ok", OrchJsonRaw(ok ? "true" : "false"))
    if IsObject(data)
        ack["data"] := data
    if (err != "")
        ack["error"] := OrchClip(err, 500)
    return "ORCH_ACK " . JsonDump(ack)
}

OrchAck(id, ok, data := "", err := "") {
    line := OrchAckLine(id, ok, data, err)
    if (OrchByteLen(line) > OrchPanelState.MaxLineBytes)
        line := OrchAckLine(id, false, "", "Resposta grande demais.")
    OrchEmit(line)
}

OrchUiStatus(state, message := "", current := "") {
    payload := Map("op", "status", "state", state)
    if (message != "")
        payload["message"] := OrchClip(message, 200)
    if (current != "")
        payload["current"] := OrchClip(current, 200)
    OrchPanelEmit("ORCH_UI", payload)
}

; OrchUiSet(Map("total", 3, ...)) ou OrchUiSet("total", 3)
OrchUiSet(valuesOrId, value := "") {
    values := (valuesOrId is Map) ? valuesOrId : Map(valuesOrId, value)
    OrchPanelEmit("ORCH_UI", Map("op", "set", "values", values))
}

; rows: lista de Map (cada um com a coluna key da tabela); remove: lista de chaves.
; Divide em linhas de ate 500 registros e abaixo do limite de bytes.
OrchUiRows(table, rows, remove := "") {
    batch := []
    for row in rows {
        batch.Push(row)
        if (batch.Length >= 500) {
            OrchUiRowsSend(table, batch, "")
            batch := []
        }
    }
    if (batch.Length > 0 || IsObject(remove))
        OrchUiRowsSend(table, batch, remove)
}

OrchUiRowsSend(table, rows, remove) {
    payload := Map("op", "rows", "table", table, "rows", rows)
    if (IsObject(remove) && remove.Length > 0)
        payload["remove"] := remove
    OrchPanelEmit("ORCH_UI", payload)
}

OrchUiLog(level, message) {
    OrchPanelEmit("ORCH_UI", Map("op", "log", "level", StrLower(level), "message", OrchClip(message, 2000)))
}

; target: id de uma tabela, "log" ou "*".
OrchUiClear(target) {
    OrchPanelEmit("ORCH_UI", Map("op", "clear", "target", target))
}

; ---------------------------------------------------------------- resultado

; Monta as linhas ORCH_RESULT (begin, rows em partes <= 48 KB, end).
; columns: lista de Map("id", ..., "label", ...). rows: listas na ordem das colunas.
OrchResultLines(id, title, columns, rows, summary := "", statusCol := "") {
    lines := []
    cols := []
    for col in columns
        cols.Push(Map("id", col["id"], "label", OrchClip(col["label"], 60)))
    begin := Map("op", "begin", "id", id, "title", OrchClip(title, 120), "columns", cols)
    if (statusCol != "")
        begin["status_column"] := statusCol
    lines.Push("ORCH_RESULT " . JsonDump(begin))

    head := "ORCH_RESULT " . JsonDump(Map("op", "rows", "id", id))
    head := SubStr(head, 1, StrLen(head) - 1) . ',"rows":['   ; abre o array antes do "}"
    limit := OrchPanelState.ResultChunkBytes
    chunk := ""
    chunkBytes := OrchByteLen(head) + 2
    for row in rows {
        if !(row is Array)
            throw Error("Cada linha do resultado precisa ser um Array (celulas na ordem das colunas).", -1)
        piece := OrchFitRow(row, limit - OrchByteLen(head) - 4)
        pieceBytes := OrchByteLen(piece) + 1
        if (chunkBytes + pieceBytes > limit && chunk != "") {
            lines.Push(head . chunk . "]}")
            chunk := ""
            chunkBytes := OrchByteLen(head) + 2
        }
        chunk .= (chunk = "" ? "" : ",") . piece
        chunkBytes += pieceBytes
    }
    if (chunk != "")
        lines.Push(head . chunk . "]}")

    fim := Map("op", "end", "id", id)
    if (summary != "")
        fim["summary"] := OrchClip(summary, 500)
    lines.Push("ORCH_RESULT " . JsonDump(fim))
    return lines
}

; Serializa a linha cortando as celulas (por caracteres, pela metade, ate caber
; em maxBytes). Se nem assim couber, devolve uma linha-aviso. Avisa uma vez.
OrchFitRow(row, maxBytes) {
    maxChars := OrchPanelState.MaxCellChars
    loop {
        cells := []
        for cell in row
            cells.Push((cell is Number) ? cell : OrchClip(cell, maxChars))
        piece := JsonDump(cells)
        if (OrchByteLen(piece) <= maxBytes)
            break
        if (maxChars <= 8) {
            cells := ["(linha grande demais, cortada)"]
            piece := JsonDump(cells)
            break
        }
        maxChars := maxChars // 2
    }
    if (maxChars < OrchPanelState.MaxCellChars || cells.Length = 1 && row.Length != 1)
        OrchPanelWarnOnce("result_row", "ORCH_RESULT: linha grande demais, celulas cortadas")
    return piece
}

OrchResult(id, title, columns, rows, summary := "", statusCol := "") {
    for line in OrchResultLines(id, title, columns, rows, summary, statusCol) {
        if (OrchByteLen(line) > OrchPanelState.MaxLineBytes) {
            OrchPanelWarnOnce("ORCH_RESULT", "ORCH_RESULT: linha acima de 64 KB descartada")
            continue
        }
        OrchEmit(line)
    }
}

; ---------------------------------------------------------------- confirmacao

; Pergunta ao operador e espera com Sleep (timers continuam rodando).
; Devolve true so se ele confirmou; false em recusa, tempo esgotado (timeoutMs > 0),
; shutdown ou pipe fechado. Nao chame de dentro de um handler (Critical).
OrchConfirm(title, message, timeoutMs := 0, okLabel := "", cancelLabel := "") {
    if (A_IsCritical)
        throw Error("OrchConfirm nao pode ser chamado dentro de um handler; use OrchDefer.", -1)
    if (OrchPanelState.ShuttingDown || OrchPanelState.PipeClosed)
        return false
    OrchPanelState.PromptSeq += 1
    id := "p" . OrchPanelState.PromptSeq
    prompt := Map("id", id, "kind", "confirm", "title", OrchClip(title, 80), "message", OrchClip(message, 1000))
    if (okLabel != "")
        prompt["ok_label"] := OrchClip(okLabel, 30)
    if (cancelLabel != "")
        prompt["cancel_label"] := OrchClip(cancelLabel, 30)
    if !OrchPanelEmit("ORCH_PROMPT", prompt)
        return false
    OrchPanelState.Pending[id] := true
    try {
        return OrchWaitReply(id, timeoutMs)
    } finally {
        OrchPanelState.Pending.Delete(id)
        if OrchPanelState.Replies.Has(id)
            OrchPanelState.Replies.Delete(id)
    }
}

OrchWaitReply(id, timeoutMs) {
    started := A_TickCount
    loop {
        if OrchPanelState.Replies.Has(id) {
            answer := OrchPanelState.Replies[id]
            return (answer is Integer && answer = 1)   ; so o true literal confirma
        }
        if (OrchPanelState.ShuttingDown || OrchPanelState.PipeClosed)
            return false
        if (timeoutMs > 0 && A_TickCount - started >= timeoutMs)
            return false
        Sleep(50)
    }
}

; ---------------------------------------------------------------- comandos

; Processa uma linha JSON vinda do stdin. Nunca lanca: linha invalida vira aviso unico.
OrchHandleLine(line) {
    try {
        cmd := OrchJsonParse(line)
    } catch {
        OrchPanelWarnOnce("cmd_json", "Comando invalido do orquestrador descartado.")
        return
    }
    if !(cmd is Map) {
        OrchPanelWarnOnce("cmd_json", "Comando invalido do orquestrador descartado.")
        return
    }
    id := cmd.Get("id", 0)
    id := IsInteger(id) ? Integer(id) : 0
    args := cmd.Get("args", "")
    if !(args is Map)
        args := Map()
    switch cmd.Get("cmd", "") {
        case "action":
            OrchRunHandler(id, OrchPanelState.Actions.Get(String(cmd.Get("name", "")), ""), args)
        case "config":
            OrchApplyConfig(id, args)
        case "prompt_reply":
            promptId := String(args.Get("prompt_id", ""))
            if OrchPanelState.Pending.Has(promptId)   ; resposta a pergunta que nao existe e ignorada
                OrchPanelState.Replies[promptId] := args.Get("answer", 0)
        case "ping":
            OrchAck(id, true)
        case "shutdown":
            try OrchAck(id, true)
            OrchShutdown(String(args.Get("reason", "")))
        default:
            OrchAck(id, false, "", "Comando desconhecido.")
    }
}

; Chama o handler e responde o ACK. Devolve true se aceitou.
OrchRunHandler(id, fn, arg) {
    if (fn = "") {
        OrchAck(id, false, "", "Acao nao suportada por este bot.")
        return false
    }
    try {
        result := fn(arg)
    } catch as err {
        OrchAck(id, false, "", err.Message)
        return false
    }
    OrchAck(id, true, (result is Map) ? result : "")
    return true
}

OrchApplyConfig(id, args) {
    values := args.Get("values", "")
    if !(values is Map)
        values := Map()
    handler := OrchPanelState.ConfigHandler
    if (handler != "" && !OrchRunHandler(id, handler, values))
        return
    OrchPanelState.Values := values
    if (handler = "")
        OrchAck(id, true)
}

; Encerra: avisa o handler, fecha com OrchDone (se o bot ainda nao fechou) e sai.
OrchShutdown(reason) {
    if (OrchPanelState.ShuttingDown)
        return
    OrchPanelState.ShuttingDown := true
    if (OrchPanelState.ShutdownHandler != "") {
        try (OrchPanelState.ShutdownHandler)(reason)
    }
    try {
        if !OrchPanelState.DoneSent
            OrchDone(true, "Sessao encerrada")
    }   ; stdout quebrado nao pode impedir a saida
    (OrchPanelState.ExitFn)()
}

; ---------------------------------------------------------------- stdin

; Acumula bytes e devolve linhas completas (UTF-8). Aceita caractere partido
; entre leituras e CRLF. Sem quebra de linha ate MaxBytes: descarta o acumulado.
class OrchLineBuffer {
    static MaxBytes := 1048576

    __New() {
        this.data := Buffer(0)
        this.len := 0
        this.discarding := false
    }

    Pending => this.len

    Feed(src, count) {
        lines := []
        if (count <= 0)
            return lines
        ptr := IsObject(src) ? src.Ptr : src
        if (this.discarding) {   ; descarta o resto da linha que estourou o limite
            skip := 0
            while (skip < count && NumGet(ptr, skip, "UChar") != 10)
                skip += 1
            if (skip >= count)
                return lines
            this.discarding := false
            ptr += skip + 1
            count -= skip + 1
            if (count <= 0)
                return lines
        }
        if (this.data.Size < this.len + count) {
            grown := Buffer(Max(this.len + count, this.data.Size * 2))
            if (this.len > 0)
                DllCall("RtlMoveMemory", "Ptr", grown, "Ptr", this.data, "UPtr", this.len)
            this.data := grown
        }
        DllCall("RtlMoveMemory", "Ptr", this.data.Ptr + this.len, "Ptr", ptr, "UPtr", count)
        scanFrom := this.len
        this.len += count

        start := 0
        pos := scanFrom
        while (pos < this.len) {
            if (NumGet(this.data, pos, "UChar") = 10) {
                lineLen := pos - start
                if (lineLen > 0 && NumGet(this.data, pos - 1, "UChar") = 13)
                    lineLen -= 1
                if (lineLen > 0)
                    lines.Push(StrGet(this.data.Ptr + start, lineLen, "UTF-8"))
                start := pos + 1
            }
            pos += 1
        }
        rest := this.len - start
        if (rest > OrchLineBuffer.MaxBytes)
        {
            rest := 0   ; linha absurda sem quebra: descarta ate a proxima quebra
            this.discarding := true
        }
        if (rest > 0 && start > 0)
            DllCall("RtlMoveMemory", "Ptr", this.data, "Ptr", this.data.Ptr + start, "UPtr", rest)
        this.len := rest
        return lines
    }
}

; Handle do stdin se for um pipe; 0 caso contrario (console, arquivo, nada).
OrchStdinPipe() {
    handle := DllCall("GetStdHandle", "Int", -10, "Ptr")
    if (handle = 0 || handle = -1)
        return 0
    FILE_TYPE_PIPE := 3
    return (DllCall("GetFileType", "Ptr", handle, "UInt") = FILE_TYPE_PIPE) ? handle : 0
}

; Le o que estiver disponivel sem bloquear e despacha as linhas.
OrchPanelPump() {
    handle := OrchPanelState.Stdin
    if (handle = 0)
        return
    ERROR_BROKEN_PIPE := 109
    Loop OrchPanelState.MaxPumpRounds {
        available := 0
        if !DllCall("PeekNamedPipe", "Ptr", handle, "Ptr", 0, "UInt", 0, "Ptr", 0, "UInt*", &available, "Ptr", 0) {
            if (A_LastError = ERROR_BROKEN_PIPE) {
                OrchPanelState.PipeClosed := true
                OrchPanelState.Stdin := 0
                OrchShutdown("pipe_fechado")
            } else {
                OrchPanelState.Stdin := 0   ; nao e um pipe utilizavel: sem comandos
            }
            return
        }
        if (available = 0)
            return
        want := Min(available, OrchPanelState.MaxReadBytes)
        buf := Buffer(want)
        got := 0
        if (!DllCall("ReadFile", "Ptr", handle, "Ptr", buf, "UInt", want, "UInt*", &got, "Ptr", 0) || got = 0)
            return
        for line in OrchPanelState.Reader.Feed(buf, got)
            OrchHandleLine(line)
    }
}

OrchPanelTick() {
    Critical
    try {
        if (A_TickCount - OrchPanelState.LastBeat >= OrchPanelState.HeartbeatMs) {
            OrchPanelState.LastBeat := A_TickCount
            OrchHeartbeat()
        }
        OrchPanelPump()
    } catch {
        ; sem dialogo de erro: aviso fixo (se o stdout tambem falhar, segue calado)
        try OrchPanelWarnOnce("tick", "Falha no leitor de comandos do painel.")
    }
}

; Liga o painel: leitor do stdin (~100 ms), heartbeat a cada 30 s e status "idle"
; (e o sinal de que o bot esta pronto). Chame depois de registrar os handlers.
OrchPanelStart() {
    if (OrchPanelState.Started)
        return
    OrchPanelState.Started := true
    if (OrchPanelState.Reader = "")
        OrchPanelState.Reader := OrchLineBuffer()
    OrchPanelState.Stdin := OrchStdinPipe()
    OrchPanelState.LastBeat := A_TickCount
    SetTimer(OrchPanelTick, OrchPanelState.TickMs, 1)   ; prioridade 1: roda mesmo durante um Sleep do bot
    OrchUiStatus("idle")
}
