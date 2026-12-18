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

    ; Tamanho estimado em memoria (soma de StrLen; numero conta 8).
    static Cost(v) {
        switch Type(v) {
            case "String":
                return StrLen(v)
            case "Map":
                n := 0
                for k, x in v
                    n += StrLen(String(k)) + PanelCheck.Cost(x)
                return n
            case "Array":
                n := 0
                for x in v
                    n += PanelCheck.Cost(x)
                return n
        }
        return 8
    }

    ; Valor de "set" conforme o tipo do item declarado: "text" (texto <= 500 ou numero), "progress"
    ; ({current,total,label?}) ou "editor" (message_editor). Devolve true e o valor em out.
    static Value(kind, v, editorMax, &out) {
        out := v
        switch kind {
            case "text":
                return PanelCheck.IsNum(v) || (PanelCheck.IsStr(v) && StrLen(v) <= PanelCheck.MaxText)
            case "progress":
                return PanelCheck.Progress(v)
            case "editor":
                return PanelCheck.Editor(v, editorMax)
        }
        return false
    }

    static Progress(v) {
        if (Type(v) != "Map" || !PanelCheck.IsNum(v.Get("current", "")) || !PanelCheck.IsNum(v.Get("total", "")))
            return false
        label := v.Get("label", "")
        return label = "" || (PanelCheck.IsStr(label) && StrLen(label) <= 200)
    }

    static Editor(v, maxLen) {
        if (Type(v) != "Map" || Type(v.Get("presets", "")) != "Array" || Type(v.Get("variables", [])) != "Array")
            return false
        if (v["presets"].Length > PanelCheck.MaxEditorPresets || v["variables"].Length > PanelCheck.MaxEditorVars)
            return false
        for p in v["presets"] {
            if (Type(p) != "Map" || !PanelCheck.IsStr(p.Get("id", "")) || !PanelCheck.IsStr(p.Get("name", "")) || !PanelCheck.IsStr(p.Get("text", "")))
                return false
            if (StrLen(p["name"]) > 60 || StrLen(p["text"]) > maxLen)
                return false
        }
        for x in v["variables"] {
            if (Type(x) != "Map" || !PanelCheck.IsStr(x.Get("placeholder", "")) || !PanelCheck.IsStr(x.Get("description", "")))
                return false
        }
        return PanelCheck.IsStr(v.Get("syntax_hint", ""))
    }

    ; Colunas de um resultado: 1 a 20, id e rotulo validos e unicos. Devolve a lista de ids ou "".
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
            ids.Push(id)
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
