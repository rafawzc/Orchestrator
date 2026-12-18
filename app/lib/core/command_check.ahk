#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\handoff.ahk"
; Valida comandos do operador contra o bloco "ui" normalizado do bot (docs\BOT-PANEL.md, 4.1, 4.3 e 6).
; A lista de acoes do bot.json e a lista branca; o widget message_editor acrescenta <w>.save/.delete/
; .select/.preview. Mensagens de erro sao fixas: nunca repetem o valor enviado.

class CommandCheck {
    static EditorSuffixes := ["save", "delete", "select", "preview"]
    static MaxPresetId := 100
    static MaxPresetName := 60

    ; Acao (Map normalizado) ou "" se a lista branca nao tem o nome.
    static Find(ui, name) {
        if (Type(ui) != "Map" || Type(name) != "String")
            return ""
        for a in ui.Get("actions", []) {
            if (a["id"] == name)
                return a
        }
        for w in ui.Get("widgets", []) {
            if (w["type"] = "message_editor" && SubStr(name, 1, StrLen(w["id"]) + 1) == w["id"] ".")
                return CommandCheck.EditorAction(w, SubStr(name, StrLen(w["id"]) + 2))
        }
        return ""
    }

    static IsEditorSuffix(suffix) {
        for s in CommandCheck.EditorSuffixes {
            if (s == suffix)  ; case-sensitive: so o id canonico em minusculas vale
                return true
        }
        return false
    }

    static EditorAction(w, suffix) {
        if !CommandCheck.IsEditorSuffix(suffix)
            return ""
        maxLen := w.Get("max_length", 5000)
        id := CommandCheck.TextField("preset_id", CommandCheck.MaxPresetId, suffix != "save")
        text := CommandCheck.TextField("text", maxLen, suffix = "save", "textarea")
        switch suffix {
            case "save":
                fields := [id, CommandCheck.TextField("name", CommandCheck.MaxPresetName, true), text]
            case "preview":
                fields := [text]
            default:
                fields := [id]
        }
        return Map("id", w["id"] "." suffix, "when", PanelSchema.DefaultWhen.Clone(), "fields", fields)
    }

    static TextField(id, maxLen, required, type := "text") => Map("id", id, "type", type, "max_length", maxLen, "required", Jsn.Bool(required))

    ; Confere args contra os campos da acao. Devolve Map("args", copia normalizada, "details", [{field,message}]).
    ; inbox: pasta de entrada do bot (campos file precisam apontar para um arquivo existente nela).
    static Args(action, args, inbox) {
        details := []
        out := Map()
        if (args = "")
            args := Map()
        if (Type(args) != "Map")
            return Map("args", out, "details", [Map("field", "args", "message", "Precisa ser um objeto.")])
        known := Map()
        for f in action["fields"]
            known[f["id"]] := f
        for k, _ in args {
            if !known.Has(k)
                details.Push(Map("field", CommandCheck.SafeKey(k), "message", "Campo desconhecido."))
        }
        if (details.Length > 0)
            return Map("args", out, "details", details)
        for f in action["fields"] {
            v := args.Has(f["id"]) ? args[f["id"]] : ""
            msg := CommandCheck.Field(f, v, inbox, &clean)
            if (msg != "")
                details.Push(Map("field", f["id"], "message", msg))
            else if (clean != "")
                out[f["id"]] := clean
        }
        return Map("args", out, "details", details)
    }

    ; Nome de campo desconhecido vem do corpo da requisicao: limita e troca o que nao e de id.
    static SafeKey(k) => RegExReplace(SubStr(String(k), 1, 40), "[^A-Za-z0-9_.-]", "_")

    static Truthy(v) => Type(v) = "ComValue" ? v == JSON.true : !!v

    static IsBool(v) => (Type(v) = "ComValue" && (v == JSON.true || v == JSON.false)) || (Type(v) = "Integer" && (v = 0 || v = 1))

    ; "" se ok; senao o motivo. clean recebe o valor normalizado ("" = ausente).
    static Field(f, v, inbox, &clean) {
        clean := ""
        required := f.Has("required") && CommandCheck.Truthy(f["required"])
        kind := f["type"]
        if (v = "" && kind != "checkbox")
            return required ? "Campo obrigatório." : ""
        switch kind {
            case "text", "textarea":
                return CommandCheck.Text(f, v, kind, &clean)
            case "number":
                return CommandCheck.Number(f, v, &clean)
            case "select":
                return CommandCheck.Select(f, v, &clean)
            case "checkbox":
                return CommandCheck.Checkbox(v, required, &clean)
            case "date":
                return CommandCheck.DateField(f, v, &clean)
            case "file":
                return CommandCheck.FileField(v, inbox, &clean)
        }
        return "Tipo de campo não suportado."
    }

    static Text(f, v, kind, &clean) {
        if (Type(v) != "String")
            return "Precisa ser texto."
        if (StrLen(v) > f.Get("max_length", 200))
            return "Texto maior que o limite de " f.Get("max_length", 200) " caracteres."
        if RegExMatch(v, kind = "textarea" ? "[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]" : "[\x00-\x1F\x7F]")
            return "Contém caractere de controle."
        clean := v
        return ""
    }

    static Number(f, v, &clean) {
        if !Router.IsNum(v)
            return "Precisa ser um número."
        if (f.Has("integer") && CommandCheck.Truthy(f["integer"]) && v != Integer(v))
            return "Precisa ser um número inteiro."
        if (f.Has("min") && v < f["min"])
            return "Menor que o mínimo (" f["min"] ")."
        if (f.Has("max") && v > f["max"])
            return "Maior que o máximo (" f["max"] ")."
        clean := v
        return ""
    }

    static Select(f, v, &clean) {
        if (Type(v) != "String")
            return "Opção inválida."
        for o in f["options"] {
            if (o["value"] == v) {
                clean := v
                return ""
            }
        }
        return "Opção inválida."
    }

    static Checkbox(v, required, &clean) {
        if (v = "")
            return required ? "Campo obrigatório." : ""
        if !CommandCheck.IsBool(v)
            return "Precisa ser verdadeiro ou falso."
        clean := Jsn.Bool(CommandCheck.Truthy(v))
        return ""
    }

    static DateField(f, v, &clean) {
        if (Type(v) != "String" || !RegExMatch(v, "^(\d{4})-(\d{2})-(\d{2})\z", &m) || !IsTime(m[1] m[2] m[3] "000000"))
            return "Data inválida (use AAAA-MM-DD)."
        today := FormatTime(A_Now, "yyyy-MM-dd")
        lo := f.Get("min_date", "")
        hi := f.Get("max_date", "")
        if (lo != "" && StrCompare(v, lo = "today" ? today : lo) < 0)
            return "Data anterior ao permitido."
        if (hi != "" && StrCompare(v, hi = "today" ? today : hi) > 0)
            return "Data posterior ao permitido."
        clean := v
        return ""
    }

    static FileField(v, inbox, &clean) {
        if (Type(v) != "String" || !Handoff.SafeName(v))
            return "Nome de arquivo inválido."
        if (inbox = "" || !FileExist(inbox "\" v) || InStr(FileExist(inbox "\" v), "D"))
            return "Arquivo não encontrado na pasta de entrada do bot."
        clean := v
        return ""
    }
}
