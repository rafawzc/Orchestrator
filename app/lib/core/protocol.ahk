#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\panel_check.ahk"
; Protocolo ORCH_* do stdout dos bots (ver bots\_sdk\orchestrator_sdk.ahk) e decodificacao
; de bytes (UTF-8 ou ANSI do Windows). Porte de internal/runner/protocol.go.

class Protocol {
    static MaxItemsPerLine := 1000000
    static MaxItemsPerRun := 10000000

    static TruncMark := " …[linha truncada]"

    ; Interpreta uma linha. Devolve um Map com: kind ("text", "heartbeat", "log", "state",
    ; "items", "itemsFailed", "done", "panel", "panelInvalid"), level, text, count, key, value,
    ; doneOk, panel ("ui", "result", "prompt", "ack"), data, reason.
    static Parse(line) {
        trimmed := Trim(line, " `t`r`n")
        if RegExMatch(trimmed, "i)^(ORCH_UI|ORCH_RESULT|ORCH_PROMPT|ORCH_ACK)(?![A-Za-z0-9_])", &pm)
            return Protocol.ParsePanel(StrUpper(pm[1]), Trim(SubStr(trimmed, pm.Len[0] + 1), " `t`r`n"))
        sp := InStr(trimmed, " ")
        word := sp ? SubStr(trimmed, 1, sp - 1) : trimmed
        rest := sp ? Trim(SubStr(trimmed, sp + 1), " `t`r`n") : ""
        switch word {
            case "ORCH_HEARTBEAT":
                return Map("kind", "heartbeat")
            case "ORCH_LOG":
                return Protocol.ParseLog(rest)
            case "ORCH_STATE_SET":
                return Protocol.ParseState(rest)
            case "ORCH_ITEMS", "ORCH_ITEMS_FAILED":
                return Protocol.ParseCount(word, rest)
            case "ORCH_DONE":
                return Protocol.ParseDone(rest)
        }
        return Map("kind", "text", "level", Protocol.GuessLevel(trimmed), "text", trimmed)
    }

    ; ORCH_UI/RESULT/PROMPT/ACK: dado real do painel (classe B). Conteudo invalido, truncado ou que
    ; nao seja objeto JSON NUNCA vira texto de log: so devolve um motivo fixo, sem o conteudo.
    static ParsePanel(word, rest) {
        kind := StrLower(SubStr(word, 6))
        if (rest = "")
            return Protocol.PanelInvalid(kind, "conteúdo ausente")
        if (SubStr(rest, -StrLen(Protocol.TruncMark)) = Protocol.TruncMark)
            return Protocol.PanelInvalid(kind, "linha truncada")
        if PanelCheck.TooDeep(rest)
            return Protocol.PanelInvalid(kind, "JSON inválido")
        obj := ""
        try obj := Jsn.Load(rest)
        if !IsObject(obj)
            return Protocol.PanelInvalid(kind, "JSON inválido")
        if (Type(obj) != "Map")
            return Protocol.PanelInvalid(kind, "conteúdo não é um objeto")
        return Map("kind", "panel", "panel", kind, "data", obj)
    }

    static PanelInvalid(kind, reason) => Map("kind", "panelInvalid", "panel", kind, "reason", reason)

    static ParseState(rest) {
        try {
            obj := Jsn.Load(rest)
            if (Type(obj) = "Map" && obj.Has("key") && Type(obj["key"]) = "String" && obj["key"] != "")
                return Map("kind", "state", "key", obj["key"], "hasValue", obj.Has("value"), "value", obj.Has("value") ? obj["value"] : "")
        }
        return Map("kind", "text", "level", "WARN", "text", "ORCH_STATE_SET inválido")
    }

    ; "ORCH_ITEMS [n]" / "ORCH_ITEMS_FAILED [n]" (n omitido vale 1). Negativo, nao numerico
    ; ou acima do limite vira aviso.
    static ParseCount(word, rest) {
        field := RegExMatch(rest, "^\S+", &m) ? m[0] : "1"
        if (!RegExMatch(field, "^[+-]?\d{1,9}$") || field + 0 < 0 || field + 0 > Protocol.MaxItemsPerLine)
            return Map("kind", "text", "level", "WARN", "text", word " com número inválido")
        return Map("kind", word = "ORCH_ITEMS" ? "items" : "itemsFailed", "count", Integer(field))
    }

    ; "[success|ok|failed|falha|erro] [mensagem]". Sem status, ou com status desconhecido
    ; (a linha inteira vira mensagem), vale sucesso. ORCH_DONE tem precedencia sobre o
    ; codigo de saida do processo.
    static ParseDone(rest) {
        rest := Trim(rest, " `t`r`n")
        sp := InStr(rest, " ")
        status := sp ? SubStr(rest, 1, sp - 1) : rest
        msg := sp ? Trim(SubStr(rest, sp + 1), " `t`r`n") : ""
        switch StrLower(status) {
            case "failed", "falha", "erro":
                return Map("kind", "done", "doneOk", false, "text", msg)
            case "", "success", "ok":
                return Map("kind", "done", "doneOk", true, "text", msg)
        }
        return Map("kind", "done", "doneOk", true, "text", rest)
    }

    static ParseLog(rest) {
        if (SubStr(rest, 1, 1) = "{") {
            try {
                obj := Jsn.Load(rest)
                if (Type(obj) = "Map") {
                    lvl := obj.Has("level") && Type(obj["level"]) = "String" ? obj["level"] : ""
                    txt := obj.Has("message") && Type(obj["message"]) = "String" ? obj["message"] : ""
                    return Map("kind", "log", "level", lvl, "text", txt)
                }
            }
        }
        sp := InStr(rest, " ")
        lvl := sp ? SubStr(rest, 1, sp - 1) : rest
        msg := sp ? Trim(SubStr(rest, sp + 1), " `t`r`n") : ""
        switch StrUpper(lvl) {
            case "DEBUG", "INFO", "WARN", "WARNING", "ERROR":
                return Map("kind", "log", "level", lvl, "text", msg)
        }
        return Map("kind", "log", "level", "INFO", "text", rest)
    }

    static GuessLevel(s) {
        if (InStr(s, "error") || InStr(s, "erro") || InStr(s, "falha") || InStr(s, "exception"))
            return "ERROR"
        if (InStr(s, "warn") || InStr(s, "aviso"))
            return "WARN"
        return "INFO"
    }

    ; Decodifica len bytes em ptr: UTF-8 valido ou, se invalido, ANSI do Windows (CP1252,
    ; padrao do FileAppend). Remove o BOM.
    static Decode(ptr, len) {
        if (len >= 3 && NumGet(ptr, 0, "UChar") = 0xEF && NumGet(ptr, 1, "UChar") = 0xBB && NumGet(ptr, 2, "UChar") = 0xBF) {
            ptr += 3
            len -= 3
        }
        if (len <= 0)
            return ""
        if Protocol.ValidUtf8(ptr, len)
            return StrGet(ptr, len, "UTF-8")
        return StrGet(ptr, len, "CP1252")
    }

    static ValidUtf8(ptr, len) {
        ; MB_ERR_INVALID_CHARS = 8: devolve 0 se ha sequencia invalida.
        return DllCall("MultiByteToWideChar", "uint", 65001, "uint", 8, "ptr", ptr, "int", len, "ptr", 0, "int", 0, "int") > 0
    }

    ; Remove do fim um caractere UTF-8 cortado ao meio (linha truncada); devolve o novo tamanho.
    static TrimPartialRune(ptr, len) {
        loop Min(3, len) {
            if Protocol.ValidUtf8(ptr, len)
                return len
            len -= 1
        }
        return len
    }
}
