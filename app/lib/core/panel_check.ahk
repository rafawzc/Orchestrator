#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Validacao dos dados que o bot manda para o painel (BOT-PANEL.md, secoes 3 e 6). A saida do bot e
; entrada nao confiavel: so passa texto e numero dentro dos limites. Nenhuma funcao daqui devolve
; ou registra o conteudo recebido; so decide se vale.

class PanelCheck {
    static IdRe := "^[a-z][a-z0-9_]{0,39}$"
    static MaxCell := 2000
    static MaxText := 500
    static MaxEditorPresets := 50
    static MaxEditorVars := 30

    static IsNum(v) => Type(v) = "Integer" || Type(v) = "Float"
    static IsStr(v) => Type(v) = "String"
    static IsCell(v) => PanelCheck.IsNum(v) || (PanelCheck.IsStr(v) && StrLen(v) <= PanelCheck.MaxCell)

    ; Texto de exibicao opcional: ausente vira "", acima do limite e truncado.
    static Display(d, name, max) {
        v := d.Get(name, "")
        return PanelCheck.IsStr(v) ? Str.Truncate(v, max) : ""
    }

    ; Tamanho estimado em memoria, conservador: 2 bytes por caractere, ~64 B por Map/Array,
    ; ~48 B por entrada de Map, 16 B por elemento de Array, 16 B por numero.
    static Cost(v) {
        switch Type(v) {
            case "String":
                return 2 * StrLen(v)
            case "Map":
                n := 64
                for k, x in v
                    n += PanelCheck.EntryCost(k, x)
                return n
            case "Array":
                n := 64
                for x in v
                    n += 16 + PanelCheck.Cost(x)
                return n
        }
        return 16
    }

    ; Uma entrada de Map (chave + valor): e a unidade cobrada e devolvida em "set".
    static EntryCost(k, v) => 48 + 2 * StrLen(String(k)) + PanelCheck.Cost(v)

    ; Valor de "set" conforme o tipo do item declarado: "text" (texto <= 500 ou numero), "progress"
    ; ({current,total,label?}) ou "editor" (message_editor). Devolve true e o valor em out.
    static Value(kind, v, editorMax, &out) {
        out := v
        switch kind {
            case "text":
                return PanelCheck.IsNum(v) || (PanelCheck.IsStr(v) && StrLen(v) <= PanelCheck.MaxText)
            case "progress":
                return PanelCheck.Progress(v, &out)
            case "editor":
                return PanelCheck.Editor(v, editorMax, &out)
        }
        return false
    }

    ; Os valores compostos sao reconstruidos so com as chaves conhecidas (nada passa cru).
    static Progress(v, &out) {
        if (Type(v) != "Map" || !PanelCheck.IsNum(v.Get("current", "")) || !PanelCheck.IsNum(v.Get("total", "")))
            return false
        label := v.Get("label", "")
        if !(label = "" || (PanelCheck.IsStr(label) && StrLen(label) <= 200))
            return false
        out := Map("current", v["current"], "total", v["total"])
        if (label != "")
            out["label"] := label
        return true
    }

    static Editor(v, maxLen, &out) {
        if (Type(v) != "Map" || Type(v.Get("presets", "")) != "Array" || Type(v.Get("variables", [])) != "Array")
            return false
        if (v["presets"].Length > PanelCheck.MaxEditorPresets || v["variables"].Length > PanelCheck.MaxEditorVars)
            return false
        hint := v.Get("syntax_hint", "")
        if !PanelCheck.IsStr(hint)
            return false
        presets := []
        for p in v["presets"] {
            if (Type(p) != "Map" || !PanelCheck.IsStr(p.Get("id", "")) || !PanelCheck.IsStr(p.Get("name", "")) || !PanelCheck.IsStr(p.Get("text", "")))
                return false
            if (StrLen(p["name"]) > 60 || StrLen(p["text"]) > maxLen)
                return false
            presets.Push(Map("id", p["id"], "name", p["name"], "text", p["text"], "selected", p.Get("selected", 0) = 1 ? 1 : 0))
        }
        vars := []
        for x in v["variables"] {
            if (Type(x) != "Map" || !PanelCheck.IsStr(x.Get("placeholder", "")) || !PanelCheck.IsStr(x.Get("description", "")))
                return false
            vars.Push(Map("placeholder", x["placeholder"], "description", x["description"]))
        }
        out := Map("presets", presets, "variables", vars, "syntax_hint", hint)
        return true
    }

    ; Profundidade de aninhamento acima do limite? (conta { e [ antes de carregar o JSON)
    static TooDeep(text, max := 64) {
        opens := StrLen(text) - StrLen(StrReplace(StrReplace(text, "{", ""), "[", ""))
        if (opens <= max)
            return false
        depth := 0
        quoted := false
        i := 1
        len := StrLen(text)
        while (i <= len) {
            ch := SubStr(text, i, 1)
            if quoted {
                if (ch = "\")
                    i += 1
                else if (ch = '"')
                    quoted := false
            } else if (ch = '"') {
                quoted := true
            } else if (ch = "{" || ch = "[") {
                depth += 1
                if (depth > max)
                    return true
            } else if (ch = "}" || ch = "]")
                depth -= 1
            i += 1
        }
        return false
    }

    ; Colunas de um resultado: 1 a 20, id e rotulo validos e unicos. Devolve a lista reconstruida
    ; [{id,label}] ou "".
    static Columns(cols) {
        if (Type(cols) != "Array" || cols.Length < 1 || cols.Length > 20)
            return ""
        ids := []
        seen := Map()
        for c in cols {
            if (Type(c) != "Map")
                return ""
            id := c.Get("id", "")
            label := c.Get("label", "")
            if (!PanelCheck.IsStr(id) || !RegExMatch(id, PanelCheck.IdRe) || seen.Has(id))
                return ""
            if (!PanelCheck.IsStr(label) || label = "" || StrLen(label) > 60)
                return ""
            seen[id] := true
            ids.Push(Map("id", id, "label", label))
        }
        return ids
    }

    ; Linhas compactas de um resultado: listas com uma celula valida por coluna.
    ; Devolve "" se estiver ok ou o motivo.
    static ResultRows(rows, colCount) {
        if (Type(rows) != "Array")
            return "linhas inválidas"
        for r in rows {
            if (Type(r) != "Array" || r.Length != colCount)
                return "linha com número de colunas errado"
            for cell in r {
                if !PanelCheck.IsCell(cell)
                    return "valor inválido"
            }
        }
        return ""
    }
}
