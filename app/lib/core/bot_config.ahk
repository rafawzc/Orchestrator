#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\command_check.ahk"
#Include "%A_LineFile%\..\secrets.ahk"
; Configuracao dos bots (docs\BOT-PANEL.md, 4.2, 4.3 e 5.4).
;
; BotConfig: regras puras sobre o bloco "settings" ja normalizado (validar um PUT, valores efetivos, campos faltando).
; BotConfigStore: data\bot_config\<id>.json com escrita atomica; segredos no SecretVault, e o JSON guarda so
; {"has_value":true,"store":"credman"|"dpapi"}. Mensagens de erro sao fixas: nunca repetem o valor enviado.

class BotConfig {
    static ControlChars := "[\x00-\x1F\x7F]"

    ; ---------------------------------------------------------------- valores efetivos

    static Today() => FormatTime(A_Now, "yyyy-MM-dd")

    static Default(f) {
        if f.Has("default")
            return (f["type"] = "date" && f["default"] = "today") ? BotConfig.Today() : f["default"]
        switch f["type"] {
            case "checkbox":
                return JSON.false
            case "number":
                return Jsn.Null
        }
        return ""
    }

    static IsRequired(f) => f.Has("required") && CommandCheck.Truthy(f["required"])

    static Same(a, b) {
        if (Type(a) = "ComValue" || Type(b) = "ComValue")
            return CommandCheck.Truthy(a) = CommandCheck.Truthy(b)
        if (Router.IsNum(a) && Router.IsNum(b))
            return a = b
        return a == b
    }

    ; enabled_if: o campo vale so quando o campo referenciado tem o valor esperado. cur: id -> valor atual.
    static Enabled(f, cur) {
        if !f.Has("enabled_if")
            return true
        ref := f["enabled_if"]["field"]
        return cur.Has(ref) && BotConfig.Same(cur[ref], f["enabled_if"]["equals"])
    }

    ; Valor salvo de um campo comum se ainda vale para o esquema atual; senao o padrao.
    static Resolve(f, saved) {
        id := f["id"]
        if !saved.Has(id)
            return BotConfig.Default(f)
        v := saved[id]
        if (f["type"] = "text" || f["type"] = "textarea") && v == ""
            return v
        if (!IsObject(v) || Type(v) = "ComValue") && CommandCheck.Field(f, v, "", &clean) = ""
            return clean != "" ? clean : v
        return BotConfig.Default(f)
    }

    ; Valor "vazio" de um campo recebido: texto em branco (null do JSON chega como "").
    static IsBlank(v) => !IsObject(v) && v == ""

    ; Todos os campos com valor efetivo. saved: valores salvos (comuns). secretFn(campo, habilitado) devolve o
    ; que vale para um segredo (o texto, ou {"has_value":bool} para a UI). Segredo desabilitado por enabled_if
    ; continua guardado, mas o bot recebe "" enquanto estiver desabilitado.
    static Build(schema, saved, secretFn) {
        cur := Map()
        for f in schema["fields"] {
            if (f["type"] != "secret")
                cur[f["id"]] := BotConfig.Resolve(f, saved)
        }
        out := Map()
        for f in schema["fields"] {
            id := f["id"]
            if (f["type"] = "secret")
                out[id] := secretFn(id, BotConfig.Enabled(f, cur))
            else
                out[id] := BotConfig.Enabled(f, cur) ? cur[id] : BotConfig.Default(f)
        }
        return out
    }

    ; Ids required sem valor. saved: o objeto "values" do arquivo (segredos como descritores).
    static Missing(schema, saved) {
        cur := Map()
        for f in schema["fields"] {
            if (f["type"] != "secret")
                cur[f["id"]] := BotConfig.Resolve(f, saved)
        }
        out := []
        for f in schema["fields"] {
            if (!BotConfig.IsRequired(f) || !BotConfig.Enabled(f, cur))
                continue
            id := f["id"]
            has := f["type"] = "secret" ? BotConfig.HasSecret(saved, id) : BotConfig.Filled(f, saved)
            if !has
                out.Push(id)
        }
        return out
    }

    static HasSecret(saved, id) => saved.Has(id) && Type(saved[id]) = "Map" && saved[id].Has("has_value") && CommandCheck.Truthy(saved[id]["has_value"])

    ; Mesma regra do PUT: obrigatorio vazio (inclusive "" salvo em texto) nao conta como preenchido.
    static Filled(f, saved) {
        if (f["type"] = "checkbox")
            return saved.Has(f["id"]) || f.Has("default")
        v := BotConfig.Resolve(f, saved)
        return Type(v) != "ComValue" && !BotConfig.IsBlank(v)
    }

    ; ---------------------------------------------------------------- validacao de um PUT

    ; body: o objeto "values" do PUT (campos desconhecidos ja foram recusados com 400 por Unknown).
    ; Devolve Map("details", [...], "values", comuns a gravar, "secrets", campo -> Map("op","set"|"clear","text")).
    static Plan(schema, saved, body) {
        plan := Map("details", [], "values", Map(), "secrets", Map())
        cur := Map()
        for f in schema["fields"] {
            if (f["type"] != "secret")
                cur[f["id"]] := body.Has(f["id"]) && !BotConfig.IsBlank(body[f["id"]]) ? body[f["id"]] : BotConfig.Default(f)
        }
        for f in schema["fields"] {
            enabled := BotConfig.Enabled(f, cur)
            if (f["type"] = "secret")
                BotConfig.PlanSecret(f, saved, body, enabled, plan)
            else if enabled
                BotConfig.PlanField(f, body, plan)
        }
        return plan
    }

    ; Primeiro campo de body que nao existe no esquema, ou "".
    static Unknown(schema, body) {
        known := Map()
        for f in schema["fields"]
            known[f["id"]] := true
        for k, _ in body {
            if !known.Has(k)
                return String(k)
        }
        return ""
    }

    static Detail(plan, id, msg) => plan["details"].Push(Map("field", id, "message", msg))

    static PlanField(f, body, plan) {
        id := f["id"]
        kind := f["type"]
        v := body.Has(id) ? body[id] : ""
        if (IsObject(v) && Type(v) != "ComValue")
            return BotConfig.Detail(plan, id, "Valor inválido.")
        blank := BotConfig.IsBlank(v)
        if (blank && (kind = "text" || kind = "textarea") && body.Has(id)) {
            if BotConfig.IsRequired(f)
                return BotConfig.Detail(plan, id, "Campo obrigatório.")
            plan["values"][id] := ""
            return
        }
        if (blank && f.Has("default"))
            return
        if (blank && kind = "checkbox")
            return BotConfig.IsRequired(f) ? BotConfig.Detail(plan, id, "Campo obrigatório.") : ""
        msg := CommandCheck.Field(f, v, "", &clean)
        if (msg != "")
            BotConfig.Detail(plan, id, msg)
        else if (clean != "")
            plan["values"][id] := clean
    }

    ; texto nao vazio = novo valor; ausente ou vazio = mantem; {"clear":true} = apaga.
    static PlanSecret(f, saved, body, enabled, plan) {
        id := f["id"]
        op := "keep"
        if (enabled && body.Has(id)) {
            v := body[id]
            op := BotConfig.SecretOp(f, v, plan)
            if (op = "")
                return
            if (op != "keep")
                plan["secrets"][id] := Map("op", op, "text", op = "set" ? v : "")
        }
        has := op = "set" || (op = "keep" && BotConfig.HasSecret(saved, id))
        if (enabled && BotConfig.IsRequired(f) && !has)
            BotConfig.Detail(plan, id, "Campo obrigatório.")
    }

    ; "set", "clear", "keep" ou "" (invalido; o detalhe ja foi registrado).
    static SecretOp(f, v, plan) {
        id := f["id"]
        if (Type(v) = "Map") {
            if (v.Count = 1 && v.Has("clear") && CommandCheck.Truthy(v["clear"]))
                return "clear"
            if (v.Count = 1 && v.Has("has_value"))
                return "keep"
            BotConfig.Detail(plan, id, "Valor inválido.")
            return ""
        }
        if (Type(v) != "String") {
            BotConfig.Detail(plan, id, "Precisa ser texto.")
            return ""
        }
        if BotConfig.IsBlank(v)
            return "keep"
        if (StrLen(v) > f["max_length"]) {
            BotConfig.Detail(plan, id, "Texto maior que o limite de " f["max_length"] " caracteres.")
            return ""
        }
        if RegExMatch(v, BotConfig.ControlChars) {
            BotConfig.Detail(plan, id, "Contém caractere de controle.")
            return ""
        }
        return "set"
    }
}

class BotConfigStore {
    __New(dir, vault) {
        this.dir := dir
        this.vault := vault
    }

    Path(botId) {
        if !Handoff.ValidId(botId)
            throw Error("id de bot inválido")
        return this.dir "\" botId ".json"
    }

    ; Map("values", ..., "updated_at", ...). Arquivo ausente ou ilegivel = configuracao vazia.
    Load(botId) {
        empty := Map("values", Map(), "updated_at", "")
        try {
            text := Fs.ReadText(this.Path(botId))
            if (Trim(text) = "")
                return empty
            doc := Jsn.Load(text)
            if (Type(doc) != "Map" || Type(doc.Get("values", "")) != "Map")
                return empty
            return Map("values", doc["values"], "updated_at", String(doc.Get("updated_at", "")))
        }
        return empty
    }

    ; Valores para o stdin do bot: padroes + salvos + texto dos segredos.
    Effective(botId, schema) {
        saved := this.Load(botId)["values"]
        return BotConfig.Build(schema, saved, (id, on) => on ? this.SecretText(botId, id, saved) : "")
    }

    ; Texto do segredo salvo; "" se nao ha. Lanca Error se existe (has_value) mas o cofre nao pode ser lido.
    SecretText(botId, id, saved) {
        if !BotConfig.HasSecret(saved, id)
            return ""
        return this.vault.Get(botId, id, saved[id].Get("store", ""))
    }

    ; Obrigatorios sem valor. verify: segredo habilitado com has_value precisa estar legivel no cofre (usado
    ; antes de iniciar o bot; a listagem usa a versao barata).
    Missing(botId, schema, verify := false) {
        saved := this.Load(botId)["values"]
        out := BotConfig.Missing(schema, saved)
        if !verify
            return out
        cur := Map()
        for f in schema["fields"] {
            if (f["type"] != "secret")
                cur[f["id"]] := BotConfig.Resolve(f, saved)
        }
        for f in schema["fields"] {
            id := f["id"]
            if (f["type"] != "secret" || !BotConfig.HasSecret(saved, id) || !BotConfig.Enabled(f, cur))
                continue
            try {
                readable := this.SecretText(botId, id, saved) != ""
            } catch {
                readable := false
            }
            if !readable
                out.Push(id)
        }
        return out
    }

    ; Valores para a UI: segredos so como {"has_value":bool}.
    Public(botId, schema) {
        doc := this.Load(botId)
        saved := doc["values"]
        vals := BotConfig.Build(schema, saved, (id, on) => Map("has_value", Jsn.Bool(BotConfig.HasSecret(saved, id))))
        return Map("values", vals, "updated_at", doc["updated_at"] != "" ? doc["updated_at"] : Jsn.Null,
            "missing", BotConfig.Missing(schema, saved))
    }

    ; Valores efetivos como ficariam depois de aplicar plan (para mandar ao bot antes de gravar).
    Proposed(botId, schema, plan) {
        saved := this.Load(botId)["values"]
        fn := (id, on) => !on ? "" : (plan["secrets"].Has(id) ? plan["secrets"][id]["text"] : this.SecretText(botId, id, saved))
        return BotConfig.Build(schema, plan["values"], fn)
    }

    ; Grava segredos primeiro e o JSON por ultimo. Se o JSON falhar, os segredos voltam ao que eram
    ; (nada parcial fica valendo). Lanca Error em caso de falha.
    Apply(botId, schema, plan) {
        prev := this.Load(botId)["values"]
        next := plan["values"].Clone()
        undo := []
        try {
            for f in schema["fields"] {
                if (f["type"] = "secret")
                    this.ApplySecret(botId, f["id"], plan, prev, next, undo)
            }
            doc := Map("values", next, "updated_at", Tempo.Iso(Tempo.Epoch()))
            Fs.WriteAtomic(this.Path(botId), Jsn.Dump(doc))
        } catch as e {
            this.Rollback(botId, undo)
            throw e
        }
    }

    ApplySecret(botId, id, plan, prev, next, undo) {
        if !plan["secrets"].Has(id) {
            if BotConfig.HasSecret(prev, id)
                next[id] := prev[id]
            return
        }
        op := plan["secrets"][id]
        ; Se o valor antigo nao pode ser lido, nao ha o que restaurar (e nunca se apaga no rollback).
        known := true
        old := ""
        try {
            old := this.SecretText(botId, id, prev)
        } catch {
            known := false
        }
        undo.Push(Map("id", id, "old", old, "known", known))
        if (op["op"] = "clear") {
            this.vault.Delete(botId, id, BotConfig.HasSecret(prev, id) ? prev[id].Get("store", "") : "")
            return
        }
        where := this.vault.Set(botId, id, op["text"])
        next[id] := Map("has_value", Jsn.Bool(true), "store", where)
    }

    Rollback(botId, undo) {
        loop undo.Length {
            u := undo[undo.Length - A_Index + 1]
            if !u["known"]
                continue
            try {
                if (u["old"] != "")
                    this.vault.Set(botId, u["id"], u["old"])
                else
                    this.vault.Delete(botId, u["id"])
            }
        }
    }
}
