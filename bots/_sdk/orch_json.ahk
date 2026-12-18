; ============================================================================
; orch_json.ahk - leitor de JSON minimo do SDK (AutoHotkey v2)
; Codigo proprio, sem dependencias. Objeto -> Map, lista -> Array,
; true/false -> 1/0, null -> "", numeros -> Integer ou Float.
; O escritor (JsonDump/JsonQuote) fica em orchestrator_sdk.ahk.
; ============================================================================

; Converte texto JSON em valor AHK. Lanca Error se o texto for invalido.
OrchJsonParse(text) {
    reader := OrchJsonReader(text)
    return reader.ParseDocument()
}

class OrchJsonReader {
    static MaxDepth := 64

    __New(text) {
        this.s := text
        this.i := 1
        this.n := StrLen(text)
    }

    ParseDocument() {
        value := this.ParseValue(0)
        this.SkipSpace()
        if (this.i <= this.n)
            this.Fail("texto depois do valor")
        return value
    }

    Fail(reason) {
        throw Error("JSON invalido: " . reason . " (posicao " . this.i . ")", -1)
    }

    SkipSpace() {
        while (this.i <= this.n) {
            c := SubStr(this.s, this.i, 1)
            if (c != " " && c != "`t" && c != "`n" && c != "`r")
                break
            this.i += 1
        }
    }

    ParseValue(depth) {
        if (depth > OrchJsonReader.MaxDepth)
            this.Fail("aninhamento demais")
        this.SkipSpace()
        if (this.i > this.n)
            this.Fail("fim inesperado")
        c := SubStr(this.s, this.i, 1)
        if (c = "{")
            return this.ParseObject(depth)
        if (c = "[")
            return this.ParseArray(depth)
        if (c = '"')
            return this.ParseString()
        if RegExMatch(c, "^[-0-9]$")
            return this.ParseNumber()
        return this.ParseLiteral()
    }

    ParseObject(depth) {
        result := Map()
        this.i += 1
        this.SkipSpace()
        if (SubStr(this.s, this.i, 1) = "}") {
            this.i += 1
            return result
        }
        loop {
            this.SkipSpace()
            if (SubStr(this.s, this.i, 1) != '"')
                this.Fail("esperava nome de campo")
            key := this.ParseString()
            this.SkipSpace()
            if (SubStr(this.s, this.i, 1) != ":")
                this.Fail("esperava ':'")
            this.i += 1
            result[key] := this.ParseValue(depth + 1)
            this.SkipSpace()
            c := SubStr(this.s, this.i, 1)
            this.i += 1
            if (c = "}")
                return result
            if (c != ",")
                this.Fail("esperava ',' ou '}'")
        }
    }

    ParseArray(depth) {
        result := []
        this.i += 1
        this.SkipSpace()
        if (SubStr(this.s, this.i, 1) = "]") {
            this.i += 1
            return result
        }
        loop {
            result.Push(this.ParseValue(depth + 1))
            this.SkipSpace()
            c := SubStr(this.s, this.i, 1)
            this.i += 1
            if (c = "]")
                return result
            if (c != ",")
                this.Fail("esperava ',' ou ']'")
        }
    }

    ParseString() {
        this.i += 1   ; aspas de abertura
        out := ""
        loop {
            if !RegExMatch(this.s, '["\\]', &m, this.i)
                this.Fail("texto sem aspas de fechamento")
            out .= SubStr(this.s, this.i, m.Pos - this.i)
            this.i := m.Pos + 1
            if (m[0] = '"')
                return out
            out .= this.ParseEscape()
        }
    }

    ParseEscape() {
        c := SubStr(this.s, this.i, 1)
        this.i += 1
        switch c {
            case '"': return '"'
            case "\": return "\"
            case "/": return "/"
            case "b": return "`b"
            case "f": return "`f"
            case "n": return "`n"
            case "r": return "`r"
            case "t": return "`t"
            case "u":
                hex := SubStr(this.s, this.i, 4)
                if !RegExMatch(hex, "^[0-9A-Fa-f]{4}$")
                    this.Fail("escape \u invalido")
                this.i += 4
                return Chr(Integer("0x" . hex))   ; pares substitutos viram UTF-16 valido
            default:
                this.Fail("escape desconhecido")
        }
    }

    ParseNumber() {
        if !RegExMatch(this.s, "A)-?\d+(\.\d+)?([eE][+-]?\d+)?", &m, this.i)
            this.Fail("numero invalido")
        this.i += StrLen(m[0])
        if (m[1] = "" && m[2] = "") {
            try return Integer(m[0])
        }
        return Float(m[0])
    }

    ParseLiteral() {
        for word, value in Map("true", 1, "false", 0, "null", "") {
            if (SubStr(this.s, this.i, StrLen(word)) = word) {
                this.i += StrLen(word)
                return value
            }
        }
        this.Fail("valor desconhecido")
    }
}
