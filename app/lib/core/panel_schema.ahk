#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Valida os blocos "ui" e "settings" do bot.json (docs\BOT-PANEL.md, secao 4).
;
; O esquema vem de arquivo do bot e e entrada NAO confiavel: tudo e conferido (tipo, enum,
; limite, padrao de id, quantidade) e o resultado e uma copia normalizada, so com chaves
; conhecidas e com os padroes preenchidos. Modulo puro: nao le arquivo nem usa estado.
;
; Entrada: Map lido com JSON.parse(texto, true) (true/false/null viram JSON.true/false/null,
; assim "1" nao passa por booleano). Mensagem de erro: so caminho e motivo fixo (ex.:
; "ui.widgets[2].columns: mais de 20 colunas"), nunca o conteudo do arquivo.

class PanelSchemaError extends Error {
}

class PanelSchema {
    static MaxErrorLen := 200
    static IdPattern := "^[a-z][a-z0-9_]{0,39}\z"
    static States := ["starting", "idle", "running", "paused", "stopping", "done", "error"]
    static DefaultWhen := ["idle", "running", "paused", "done", "error"]
    static Tones := ["neutral", "info", "ok", "warn", "error"]
    static StatFormats := ["number", "text", "duration"]
    static ColFormats := ["text", "number", "money", "date", "datetime"]
    static Styles := ["primary", "default", "danger"]
    static WidgetKeys := Map(
        "status", ["id", "type"],
        "stats", ["id", "type", "items"],
        "progress", ["id", "type", "label"],
        "text", ["id", "type", "label", "tone"],
        "table", ["id", "type", "label", "key", "columns", "max_rows", "filter"],
        "log", ["id", "type", "max_lines", "filter"],
        "actions", ["id", "type", "label", "actions"],
        "message_editor", ["id", "type", "label", "button_label", "max_length", "hint"])
    static FieldKeys := ["id", "label", "help", "type", "required", "default", "enabled_if"]
    static FieldTypeKeys := Map(
        "text", ["max_length"], "textarea", ["max_length", "rows"], "number", ["min", "max", "integer"],
        "select", ["options"], "checkbox", [], "date", ["min_date", "max_date"], "secret", ["max_length"],
        "file", ["accept"])
    static LengthRule := Map("text", [1, 2000, 200], "textarea", [1, 20000, 5000], "secret", [1, 500, 200])

    ; m: o bot.json inteiro. Devolve Map("ui", Map|"", "settings", Map|"", "error", texto|"").
    ; Um bloco invalido e descartado sem derrubar o outro.
    static Check(m) {
        out := Map("ui", "", "settings", "", "error", "")
        errors := []
        for kind in ["ui", "settings"] {
            if !m.Has(kind)
                continue
            try {
                out[kind] := kind = "ui" ? PanelSchema.Ui(m[kind]) : PanelSchema.Settings(m[kind])
            } catch PanelSchemaError as e {
                errors.Push(e.Message)
            } catch {
                errors.Push(kind ": esquema invalido")  ; erro inesperado: sem e.Message
            }
        }
        err := ""
        for e in errors
            err .= (err = "" ? "" : "; ") e
        out["error"] := SubStr(err, 1, PanelSchema.MaxErrorLen)
        return out
    }

    ; ------------------------------------------------------------ primitivas

    static Bad(path, why) {
        throw PanelSchemaError(path ": " why)
    }

    static In(list, v) {
        if (Type(v) != "String")
            return false
        for x in list {
            if (x == v)
                return true
        }
        return false
    }

    static IsBool(v) => Type(v) = "ComValue" && ComObjType(v) = 0xB

    static IsNum(v) => Type(v) = "Integer" || Type(v) = "Float"

    ; Objeto cujas chaves estao todas em allowed. A chave desconhecida nao e repetida na mensagem.
    static Obj(v, path, allowed) {
        if (Type(v) != "Map")
            PanelSchema.Bad(path, "deve ser um objeto")
        for k, _ in v {
            if !PanelSchema.In(allowed, k)
                PanelSchema.Bad(path, "campo desconhecido")
        }
        return v
    }

    static Req(m, key, path) {
        if !m.Has(key)
            PanelSchema.Bad(path, 'campo obrigatório "' key '"')
        return m[key]
    }

    static Arr(v, path, lo, hi, noun := "itens") {
        if (Type(v) != "Array")
            PanelSchema.Bad(path, "deve ser uma lista")
        if (v.Length > hi)
            PanelSchema.Bad(path, "mais de " hi " " noun)
        if (v.Length < lo)
            PanelSchema.Bad(path, "precisa de pelo menos " lo " " noun)
        return v
    }

    static Text(v, path, lo, hi) {
        if (Type(v) != "String" || StrLen(v) < lo || StrLen(v) > hi)
            PanelSchema.Bad(path, "deve ser texto de " lo " a " hi " caracteres")
        if RegExMatch(v, "[\x00-\x1F\x7F]")
            PanelSchema.Bad(path, "contém caractere de controle")
        return v
    }

    ; Texto de rotulo/ajuda/mensagem: alem das regras de Text, nada que pareca HTML.
    static Label(v, path, lo, hi) {
        PanelSchema.Text(v, path, lo, hi)
        if RegExMatch(v, "<[A-Za-z/!?]")
            PanelSchema.Bad(path, "não pode conter HTML")
        return v
    }

    static Id(v, path) {
        if (Type(v) != "String" || !RegExMatch(v, PanelSchema.IdPattern) || RegExMatch(v, "[\x00-\x1F\x7F]"))
            PanelSchema.Bad(path, "id inválido")
        return v
    }

    static Enum(v, path, list) {
        if !PanelSchema.In(list, v)
            PanelSchema.Bad(path, "valor não permitido")
        return v
    }

    static Bool(v, path) {
        if !PanelSchema.IsBool(v)
            PanelSchema.Bad(path, "deve ser verdadeiro ou falso")
        return v
    }

    static Int(v, path, lo, hi) {
        if (Type(v) != "Integer" || v < lo || v > hi)
            PanelSchema.Bad(path, "deve ser inteiro de " lo " a " hi)
        return v
    }

    static Num(v, path) {
        if (!PanelSchema.IsNum(v) || Abs(v) > 1e15)
            PanelSchema.Bad(path, "deve ser número finito de até 1e15")
        return v
    }

    ; Valor simples usado em equals: texto curto, numero ou booleano.
    static Scalar(v, path) {
        if PanelSchema.IsBool(v) || PanelSchema.IsNum(v)
            return v
        return PanelSchema.Text(v, path, 0, 100)
    }

    ; Copia a chave opcional k de m para out validando com fn; padrao so entra se informado.
    static Opt(m, out, k, path, fn, def := unset) {
        if m.Has(k)
            out[k] := fn(m[k], path "." k)
        else if IsSet(def)
            out[k] := def
    }

    static DateValue(v, path, allowToday := true) {
        if (allowToday && v == "today")
            return v
        if (Type(v) != "String" || !RegExMatch(v, "^(\d{4})-(\d{2})-(\d{2})\z", &d))
            PanelSchema.Bad(path, "data deve ser AAAA-MM-DD" (allowToday ? " ou today" : ""))
        y := Integer(d[1]), mo := Integer(d[2]), dd := Integer(d[3])
        leap := (Mod(y, 4) = 0 && Mod(y, 100) != 0) || Mod(y, 400) = 0
        days := [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        if (mo < 1 || mo > 12 || dd < 1 || dd > days[mo])
            PanelSchema.Bad(path, "data inexistente")
        return v
    }

    ; ------------------------------------------------------------------- ui

    static Ui(u) {
        p := "ui"
        PanelSchema.Obj(u, p, ["idle_timeout_minutes", "actions", "toolbar", "widgets", "sections", "results", "guide"])
        out := Map()
        out["idle_timeout_minutes"] := u.Has("idle_timeout_minutes") ? PanelSchema.Int(u["idle_timeout_minutes"], p ".idle_timeout_minutes", 5, 1440) : 120
        out["actions"] := PanelSchema.Actions(PanelSchema.Req(u, "actions", p), p ".actions")
        actionIds := PanelSchema.IdSet(out["actions"])
        out["toolbar"] := u.Has("toolbar") ? PanelSchema.Refs(u["toolbar"], p ".toolbar", actionIds, 0, 8) : []
        out["widgets"] := PanelSchema.Widgets(PanelSchema.Req(u, "widgets", p), p ".widgets", actionIds)
        if u.Has("sections")
            out["sections"] := PanelSchema.Sections(u["sections"], p ".sections", PanelSchema.IdSet(out["widgets"]))
        if u.Has("results")
            out["results"] := PanelSchema.Results(u["results"], p ".results")
        if u.Has("guide")
            out["guide"] := PanelSchema.Guide(u["guide"], p ".guide")
        return out
    }

    static IdSet(list) {
        s := Map()
        for x in list
            s[x["id"]] := true
        return s
    }

    ; Lista de ids unicos que existem em known (lo a hi itens).
    static Refs(v, path, known, lo, hi) {
        PanelSchema.Arr(v, path, lo, hi)
        seen := Map()
        out := []
        for i, id in v {
            ip := path "[" i "]"
            PanelSchema.Id(id, ip)
            if !known.Has(id)
                PanelSchema.Bad(ip, "id não existe")
            if seen.Has(id)
                PanelSchema.Bad(ip, "id repetido")
            seen[id] := true
            out.Push(id)
        }
        return out
    }

    static Results(r, path) {
        PanelSchema.Obj(r, path, ["label", "copy_header_default"])
        out := Map("label", "Ver resultados", "copy_header_default", Jsn.Bool(false))
        PanelSchema.Opt(r, out, "label", path, (v, p) => PanelSchema.Label(v, p, 1, 60))
        PanelSchema.Opt(r, out, "copy_header_default", path, (v, p) => PanelSchema.Bool(v, p))
        return out
    }

    ; Manual "Como usar" do painel: so texto (sem HTML), em secoes com passos.
    static Guide(g, path) {
        PanelSchema.Obj(g, path, ["label", "intro", "sections"])
        out := Map("label", "Como usar")
        PanelSchema.Opt(g, out, "label", path, (v, p) => PanelSchema.Label(v, p, 1, 30))
        PanelSchema.Opt(g, out, "intro", path, (v, p) => PanelSchema.Label(v, p, 1, 300))
        list := PanelSchema.Arr(PanelSchema.Req(g, "sections", path), path ".sections", 1, 10, "seções")
        sections := []
        for i, s in list {
            sp := path ".sections[" i "]"
            PanelSchema.Obj(s, sp, ["title", "steps"])
            title := PanelSchema.Label(PanelSchema.Req(s, "title", sp), sp ".title", 1, 60)
            steps := []
            for j, t in PanelSchema.Arr(PanelSchema.Req(s, "steps", sp), sp ".steps", 1, 12, "passos")
                steps.Push(PanelSchema.Label(t, sp ".steps[" j "]", 1, 300))
            sections.Push(Map("title", title, "steps", steps))
        }
        out["sections"] := sections
        return out
    }

    static Sections(list, path, widgetIds) {
        PanelSchema.Arr(list, path, 2, 8, "seções")
        out := []
        ids := Map()
        placed := Map()
        for i, s in list {
            sp := path "[" i "]"
            PanelSchema.Obj(s, sp, ["id", "label", "widgets"])
            id := PanelSchema.Id(PanelSchema.Req(s, "id", sp), sp ".id")
            if ids.Has(id)
                PanelSchema.Bad(sp ".id", "id repetido")
            ids[id] := true
            label := PanelSchema.Label(PanelSchema.Req(s, "label", sp), sp ".label", 1, 60)
            refs := PanelSchema.Refs(PanelSchema.Req(s, "widgets", sp), sp ".widgets", widgetIds, 1, 20)
            for j, w in refs {
                if placed.Has(w)
                    PanelSchema.Bad(sp ".widgets[" j "]", "widget já está em outra seção")
                placed[w] := true
            }
            out.Push(Map("id", id, "label", label, "widgets", refs))
        }
        if (placed.Count != widgetIds.Count)
            PanelSchema.Bad(path, "todo widget precisa estar em exatamente uma seção")
        return out
    }

    ; ----------------------------------------------------------------- acoes

    static Actions(list, path) {
        PanelSchema.Arr(list, path, 1, 20, "ações")
        out := []
        ids := Map()
        for i, a in list {
            ap := path "[" i "]"
            act := PanelSchema.Action(a, ap)
            if ids.Has(act["id"])
                PanelSchema.Bad(ap ".id", "id repetido")
            ids[act["id"]] := true
            out.Push(act)
        }
        return out
    }

    static Action(a, path) {
        PanelSchema.Obj(a, path, ["id", "label", "style", "when", "confirm", "fields", "inline"])
        out := Map("id", PanelSchema.Id(PanelSchema.Req(a, "id", path), path ".id"),
            "label", PanelSchema.Label(PanelSchema.Req(a, "label", path), path ".label", 1, 30),
            "style", "default", "when", PanelSchema.DefaultWhen.Clone(), "inline", Jsn.Bool(false))
        PanelSchema.Opt(a, out, "style", path, (v, p) => PanelSchema.Enum(v, p, PanelSchema.Styles))
        PanelSchema.Opt(a, out, "when", path, (v, p) => PanelSchema.When(v, p))
        PanelSchema.Opt(a, out, "confirm", path, (v, p) => PanelSchema.Label(v, p, 1, 300))
        PanelSchema.Opt(a, out, "inline", path, (v, p) => PanelSchema.Bool(v, p))
        out["fields"] := a.Has("fields") ? PanelSchema.Fields(a["fields"], path ".fields", 0, 8, "action") : []
        return out
    }

    static When(v, path) {
        PanelSchema.Arr(v, path, 1, PanelSchema.States.Length, "estados")
        out := []
        for i, s in v {
            PanelSchema.Enum(s, path "[" i "]", PanelSchema.States)
            out.Push(s)
        }
        return out
    }

    ; --------------------------------------------------------------- widgets

    static Widgets(list, path, actionIds) {
        PanelSchema.Arr(list, path, 1, 20, "widgets")
        out := []
        ids := Map()
        setIds := Map()
        singles := Map()
        for i, w in list {
            wp := path "[" i "]"
            item := PanelSchema.Widget(w, wp, actionIds)
            if ids.Has(item["id"])
                PanelSchema.Bad(wp ".id", "id repetido")
            ids[item["id"]] := true
            PanelSchema.CheckSingle(item["type"], singles, wp)
            PanelSchema.CollectSetIds(item, setIds, wp)
            out.Push(item)
        }
        return out
    }

    static CheckSingle(kind, singles, wp) {
        if !PanelSchema.In(["status", "log", "message_editor"], kind)
            return
        if singles.Has(kind)
            PanelSchema.Bad(wp, "só pode haver um widget deste tipo")
        singles[kind] := true
    }

    ; Ids usados em "set" (itens de stats e widgets text, progress e message_editor) sao unicos entre si.
    static CollectSetIds(item, setIds, wp) {
        ids := []
        if PanelSchema.In(["text", "progress", "message_editor"], item["type"])
            ids.Push([item["id"], wp ".id"])
        if (item["type"] = "stats") {
            for i, it in item["items"]
                ids.Push([it["id"], wp ".items[" i "].id"])
        }
        for x in ids {
            if setIds.Has(x[1])
                PanelSchema.Bad(x[2], "id repetido entre os valores do painel")
            setIds[x[1]] := true
        }
    }

    static Widget(w, path, actionIds) {
        if (Type(w) != "Map")
            PanelSchema.Bad(path, "deve ser um objeto")
        kind := PanelSchema.Enum(PanelSchema.Req(w, "type", path), path ".type", ["status", "stats", "progress", "text", "table", "log", "actions", "message_editor"])
        PanelSchema.Obj(w, path, PanelSchema.WidgetKeys[kind])
        out := Map("id", PanelSchema.Id(PanelSchema.Req(w, "id", path), path ".id"), "type", kind)
        switch kind {
            case "stats":
                out["items"] := PanelSchema.StatItems(PanelSchema.Req(w, "items", path), path ".items")
            case "progress":
                PanelSchema.Opt(w, out, "label", path, (v, p) => PanelSchema.Label(v, p, 1, 60))
            case "text":
                PanelSchema.Opt(w, out, "label", path, (v, p) => PanelSchema.Label(v, p, 1, 60))
                PanelSchema.Opt(w, out, "tone", path, (v, p) => PanelSchema.Enum(v, p, PanelSchema.Tones))
            case "table":
                PanelSchema.Table(w, out, path)
            case "log":
                out["max_lines"] := w.Has("max_lines") ? PanelSchema.Int(w["max_lines"], path ".max_lines", 50, 500) : 300
                out["filter"] := w.Has("filter") ? PanelSchema.Bool(w["filter"], path ".filter") : Jsn.Bool(false)
            case "actions":
                PanelSchema.Opt(w, out, "label", path, (v, p) => PanelSchema.Label(v, p, 1, 60))
                out["actions"] := PanelSchema.Refs(PanelSchema.Req(w, "actions", path), path ".actions", actionIds, 1, 8)
            case "message_editor":
                PanelSchema.Editor(w, out, path)
        }
        return out
    }

    static StatItems(list, path) {
        PanelSchema.Arr(list, path, 1, 12, "itens")
        out := []
        ids := Map()
        for i, it in list {
            ip := path "[" i "]"
            PanelSchema.Obj(it, ip, ["id", "label", "tone", "format"])
            item := Map("id", PanelSchema.Id(PanelSchema.Req(it, "id", ip), ip ".id"),
                "label", PanelSchema.Label(PanelSchema.Req(it, "label", ip), ip ".label", 1, 60), "format", "number")
            if ids.Has(item["id"])
                PanelSchema.Bad(ip ".id", "id repetido")
            ids[item["id"]] := true
            PanelSchema.Opt(it, item, "tone", ip, (v, p) => PanelSchema.Enum(v, p, PanelSchema.Tones))
            PanelSchema.Opt(it, item, "format", ip, (v, p) => PanelSchema.Enum(v, p, PanelSchema.StatFormats))
            out.Push(item)
        }
        return out
    }

    static Editor(w, out, path) {
        out["label"] := PanelSchema.Label(PanelSchema.Req(w, "label", path), path ".label", 1, 60)
        out["button_label"] := "Editar mensagem"
        out["max_length"] := 5000
        PanelSchema.Opt(w, out, "button_label", path, (v, p) => PanelSchema.Label(v, p, 1, 30))
        PanelSchema.Opt(w, out, "max_length", path, (v, p) => PanelSchema.Int(v, p, 1, 20000))
        PanelSchema.Opt(w, out, "hint", path, (v, p) => PanelSchema.Label(v, p, 1, 200))
    }

    static Table(w, out, path) {
        out["label"] := PanelSchema.Label(PanelSchema.Req(w, "label", path), path ".label", 1, 60)
        out["columns"] := PanelSchema.Columns(PanelSchema.Req(w, "columns", path), path ".columns")
        key := PanelSchema.Id(PanelSchema.Req(w, "key", path), path ".key")
        if !PanelSchema.IdSet(out["columns"]).Has(key)
            PanelSchema.Bad(path ".key", "precisa ser o id de uma coluna")
        out["key"] := key
        out["max_rows"] := w.Has("max_rows") ? PanelSchema.Int(w["max_rows"], path ".max_rows", 1, 5000) : 1000
        out["filter"] := w.Has("filter") ? PanelSchema.Bool(w["filter"], path ".filter") : Jsn.Bool(false)
    }

    static Columns(list, path) {
        PanelSchema.Arr(list, path, 1, 20, "colunas")
        out := []
        ids := Map()
        for i, c in list {
            cp := path "[" i "]"
            PanelSchema.Obj(c, cp, ["id", "label", "width", "format", "tones"])
            col := Map("id", PanelSchema.Id(PanelSchema.Req(c, "id", cp), cp ".id"),
                "label", PanelSchema.Label(PanelSchema.Req(c, "label", cp), cp ".label", 1, 60))
            if ids.Has(col["id"])
                PanelSchema.Bad(cp ".id", "id repetido")
            ids[col["id"]] := true
            PanelSchema.Opt(c, col, "width", cp, (v, p) => PanelSchema.Int(v, p, 40, 600))
            PanelSchema.Opt(c, col, "format", cp, (v, p) => PanelSchema.Enum(v, p, PanelSchema.ColFormats))
            PanelSchema.Opt(c, col, "tones", cp, (v, p) => PanelSchema.ColTones(v, p))
            out.Push(col)
        }
        return out
    }

    ; {valor: tom}, ate 20. O valor-chave nao e repetido nas mensagens.
    static ColTones(v, path) {
        if (Type(v) != "Map")
            PanelSchema.Bad(path, "deve ser um objeto")
        if (v.Count > 20)
            PanelSchema.Bad(path, "mais de 20 tons")
        out := Map()
        for k, tone in v {
            PanelSchema.Text(k, path, 1, 100)
            PanelSchema.Enum(tone, path, PanelSchema.Tones)
            out[k] := tone
        }
        return out
    }

    ; -------------------------------------------------------------- settings

    static Settings(s) {
        p := "settings"
        PanelSchema.Obj(s, p, ["groups", "fields"])
        out := Map()
        out["fields"] := PanelSchema.Fields(PanelSchema.Req(s, "fields", p), p ".fields", 1, 40, "settings")
        if s.Has("groups")
            out["groups"] := PanelSchema.Groups(s["groups"], p ".groups", PanelSchema.IdSet(out["fields"]))
        return out
    }

    static Groups(list, path, fieldIds) {
        PanelSchema.Arr(list, path, 1, 40, "grupos")
        out := []
        placed := Map()
        for i, g in list {
            gp := path "[" i "]"
            PanelSchema.Obj(g, gp, ["label", "fields"])
            label := PanelSchema.Label(PanelSchema.Req(g, "label", gp), gp ".label", 1, 60)
            refs := PanelSchema.Refs(PanelSchema.Req(g, "fields", gp), gp ".fields", fieldIds, 1, 40)
            for j, f in refs {
                if placed.Has(f)
                    PanelSchema.Bad(gp ".fields[" j "]", "campo já está em outro grupo")
                placed[f] := true
            }
            out.Push(Map("label", label, "fields", refs))
        }
        return out
    }

    ; ---------------------------------------------------------------- campos

    ; ctx: "action" (aceita file, no maximo 1) ou "settings" (aceita secret e confirm_on).
    static Fields(list, path, lo, hi, ctx) {
        PanelSchema.Arr(list, path, lo, hi, "campos")
        out := []
        ids := Map()
        files := 0
        for i, f in list {
            fp := path "[" i "]"
            field := PanelSchema.Field(f, fp, ctx)
            if ids.Has(field["id"])
                PanelSchema.Bad(fp ".id", "id repetido")
            ids[field["id"]] := true
            if (field["type"] = "file" && ++files > 1)
                PanelSchema.Bad(fp, "só pode haver um campo de arquivo por ação")
            out.Push(field)
        }
        for i, field in out {
            if field.Has("enabled_if") {
                ref := field["enabled_if"]["field"]
                if (!ids.Has(ref) || ref == field["id"])
                    PanelSchema.Bad(path "[" i "].enabled_if", "campo de referência inválido")
            }
        }
        return out
    }

    static Field(f, path, ctx) {
        if (Type(f) != "Map")
            PanelSchema.Bad(path, "deve ser um objeto")
        types := ["text", "textarea", "number", "select", "checkbox", "date", ctx = "settings" ? "secret" : "file"]
        kind := PanelSchema.Enum(PanelSchema.Req(f, "type", path), path ".type", types)
        allowed := PanelSchema.FieldKeys.Clone()
        for k in PanelSchema.FieldTypeKeys[kind]
            allowed.Push(k)
        if (ctx = "settings")
            allowed.Push("confirm_on")
        PanelSchema.CheckFieldKeys(f, path, allowed, kind)
        out := Map("id", PanelSchema.Id(PanelSchema.Req(f, "id", path), path ".id"),
            "label", PanelSchema.Label(PanelSchema.Req(f, "label", path), path ".label", 1, 60),
            "type", kind, "required", Jsn.Bool(false))
        PanelSchema.Opt(f, out, "help", path, (v, p) => PanelSchema.Label(v, p, 1, 200))
        PanelSchema.Opt(f, out, "required", path, (v, p) => PanelSchema.Bool(v, p))
        PanelSchema.TypeRules(f, out, path, kind)
        if f.Has("enabled_if")
            out["enabled_if"] := PanelSchema.EnabledIf(f["enabled_if"], path ".enabled_if")
        if f.Has("confirm_on")
            out["confirm_on"] := PanelSchema.ConfirmOn(f["confirm_on"], path ".confirm_on")
        return out
    }

    ; Chave conhecida mas que nao vale para o tipo (ex.: rows em text): erro com o nome da chave do contrato.
    static CheckFieldKeys(f, path, allowed, kind) {
        known := ["id", "label", "help", "type", "required", "default", "enabled_if", "max_length", "rows", "min", "max", "integer",
            "options", "min_date", "max_date", "accept", "confirm_on"]
        for k, _ in f {
            if PanelSchema.In(allowed, k)
                continue
            if PanelSchema.In(known, k)
                PanelSchema.Bad(path, 'campo "' k '" não vale para o tipo ' kind)
            PanelSchema.Bad(path, "campo desconhecido")
        }
    }

    static TypeRules(f, out, path, kind) {
        switch kind {
            case "text", "textarea", "secret":
                PanelSchema.TextRules(f, out, path, kind)
            case "number":
                PanelSchema.NumberRules(f, out, path)
            case "select":
                PanelSchema.SelectRules(f, out, path)
            case "checkbox":
                PanelSchema.Opt(f, out, "default", path, (v, p) => PanelSchema.Bool(v, p))
            case "date":
                PanelSchema.DateRules(f, out, path)
            case "file":
                PanelSchema.FileRules(f, out, path)
        }
    }

    static TextRules(f, out, path, kind) {
        rule := PanelSchema.LengthRule[kind]
        maxLen := f.Has("max_length") ? PanelSchema.Int(f["max_length"], path ".max_length", rule[1], rule[2]) : rule[3]
        out["max_length"] := maxLen
        if (kind = "secret") {
            if f.Has("default")
                PanelSchema.Bad(path ".default", "segredo não tem valor padrão")
            return
        }
        if (kind = "textarea" && f.Has("rows"))
            out["rows"] := PanelSchema.Int(f["rows"], path ".rows", 2, 20)
        if f.Has("default") {
            v := f["default"]
            if (Type(v) != "String" || StrLen(v) > maxLen)
                PanelSchema.Bad(path ".default", "deve ser texto de até " maxLen " caracteres")
            if RegExMatch(v, kind = "textarea" ? "[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]" : "[\x00-\x1F\x7F]")
                PanelSchema.Bad(path ".default", "contém caractere de controle")
            out["default"] := v
        }
    }

    static NumberRules(f, out, path) {
        isInt := f.Has("integer") ? PanelSchema.Bool(f["integer"], path ".integer") : false
        out["integer"] := Jsn.Bool(isInt)
        for k in ["min", "max"] {
            if f.Has(k)
                out[k] := PanelSchema.Num(f[k], path "." k)
        }
        if (out.Has("min") && out.Has("max") && out["min"] > out["max"])
            PanelSchema.Bad(path, "min maior que max")
        if !f.Has("default")
            return
        v := PanelSchema.Num(f["default"], path ".default")
        if ((isInt && v != Integer(v)) || (out.Has("min") && v < out["min"]) || (out.Has("max") && v > out["max"]))
            PanelSchema.Bad(path ".default", "fora do permitido para o campo")
        out["default"] := v
    }

    static SelectRules(f, out, path) {
        opts := PanelSchema.Arr(PanelSchema.Req(f, "options", path), path ".options", 1, 50, "opções")
        norm := []
        values := Map()
        for i, o in opts {
            op := path ".options[" i "]"
            PanelSchema.Obj(o, op, ["value", "label"])
            val := PanelSchema.Text(PanelSchema.Req(o, "value", op), op ".value", 1, 100)
            if values.Has(val)
                PanelSchema.Bad(op ".value", "valor repetido")
            values[val] := true
            norm.Push(Map("value", val, "label", PanelSchema.Label(PanelSchema.Req(o, "label", op), op ".label", 1, 60)))
        }
        out["options"] := norm
        if f.Has("default") {
            if (Type(f["default"]) != "String" || !values.Has(f["default"]))
                PanelSchema.Bad(path ".default", "precisa ser um dos valores de options")
            out["default"] := f["default"]
        }
    }

    static DateRules(f, out, path) {
        for k in ["min_date", "max_date"] {
            if f.Has(k)
                out[k] := PanelSchema.DateValue(f[k], path "." k)
        }
        if f.Has("default")
            out["default"] := PanelSchema.DateValue(f["default"], path ".default")
        if (out.Has("min_date") && out.Has("max_date") && out["min_date"] != "today" && out["max_date"] != "today"
            && StrCompare(out["min_date"], out["max_date"]) > 0)
            PanelSchema.Bad(path, "min_date maior que max_date")
    }

    static FileRules(f, out, path) {
        if f.Has("default")
            PanelSchema.Bad(path ".default", "arquivo não tem valor padrão")
        acc := PanelSchema.Arr(PanelSchema.Req(f, "accept", path), path ".accept", 1, 5, "extensões")
        norm := []
        for i, ext in acc {
            if (Type(ext) != "String" || !RegExMatch(ext, "^\.[a-z0-9]{1,8}\z"))
                PanelSchema.Bad(path ".accept[" i "]", "extensão inválida")
            norm.Push(ext)
        }
        out["accept"] := norm
    }

    static EnabledIf(v, path) {
        PanelSchema.Obj(v, path, ["field", "equals"])
        return Map("field", PanelSchema.Id(PanelSchema.Req(v, "field", path), path ".field"),
            "equals", PanelSchema.Scalar(PanelSchema.Req(v, "equals", path), path ".equals"))
    }

    static ConfirmOn(v, path) {
        PanelSchema.Obj(v, path, ["equals", "message"])
        return Map("equals", PanelSchema.Scalar(PanelSchema.Req(v, "equals", path), path ".equals"),
            "message", PanelSchema.Label(PanelSchema.Req(v, "message", path), path ".message", 1, 300))
    }
}
