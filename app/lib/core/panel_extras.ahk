#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\panel_check.ahk"
; Parte do PanelStore: resultados (ORCH_RESULT), perguntas (ORCH_PROMPT) e respostas a comandos
; (ORCH_ACK). Cada funcao devolve "" se aceitou ou um motivo FIXO, sem o conteudo recebido.

class PanelExtras {
    static MaxResults := 20
    static MaxSeen := 1000
    static MaxAutoDeclines := 8
    static MaxAckData := 32768
    static MaxAckError := 500
    static ResultIdRe := "^[A-Za-z0-9_.-]{1,64}$"
    static PromptIdRe := "^[A-Za-z0-9_-]{1,32}$"

    ; ---------------------------------------------------------------- resultados

    static Result(store, p, d) {
        op := d.Get("op", "")
        if !PanelCheck.IsStr(op)
            return "operação desconhecida"
        switch op {
            case "begin":
                return PanelExtras.Begin(store, p, d)
            case "rows":
                return PanelExtras.Rows(store, p, d)
            case "end":
                return PanelExtras.End(store, p, d)
        }
        return "operação desconhecida"
    }

    static Find(p, d, &res) {
        id := d.Get("id", "")
        res := ""
        if !PanelCheck.IsStr(id)
            return "id inválido"
        for r in p.results {
            if (r["id"] = id) {
                res := r
                break
            }
        }
        if !IsObject(res)
            return "resultado desconhecido"
        return res["ended"] ? "resultado já encerrado" : ""
    }

    static Begin(store, p, d) {
        id := d.Get("id", "")
        if (!PanelCheck.IsStr(id) || !RegExMatch(id, PanelExtras.ResultIdRe))
            return "id inválido"
        if p.resultSeen.Has(id)
            return "resultado repetido"
        if (p.resultSeen.Count >= PanelExtras.MaxSeen)
            return "resultados demais na execução"
        title := d.Get("title", "")
        cols := PanelCheck.Columns(d.Get("columns", ""))
        if (!PanelCheck.IsStr(title) || title = "")
            return "título inválido"
        if !IsObject(cols)
            return "colunas inválidas"
        statusCol := d.Get("status_column", "")
        if (statusCol != "" && (!PanelCheck.IsStr(statusCol) || !PanelExtras.HasColumn(cols, statusCol)))
            return "coluna de status inválida"
        res := Map("id", id, "title", Str.Truncate(title, 200), "columns", cols, "status_column", statusCol,
            "rows", [], "summary", "", "incompleto", false, "truncated", false, "ended", false, "colCount", cols.Length)
        return PanelExtras.Add(store, p, res, d)
    }

    ; Guarda o resultado novo (descartando o mais antigo se passar de 20) e aplica o atalho rows/end.
    static HasColumn(cols, id) {
        for c in cols {
            if (c["id"] = id)
                return true
        }
        return false
    }

    static Add(store, p, res, d) {
        cost := PanelCheck.Cost(res["title"]) + PanelCheck.Cost(res["columns"])
        while (p.results.Length >= PanelExtras.MaxResults) {
            PanelExtras.Evict(store, p)
            store.Limit(p, "results", "Limite de " PanelExtras.MaxResults " resultados; o mais antigo foi descartado.")
        }
        if !store.CanCharge(p, cost) {
            store.Limit(p, "results", "Limite de memória do painel atingido; resultado novo descartado.")
            return ""
        }
        store.Charge(p, cost)
        p.resultSeen[res["id"]] := true
        p.results.Push(res)
        PanelExtras.Announce(store, p, res)
        reason := d.Has("rows") ? PanelExtras.AddRows(store, p, res, d["rows"]) : ""
        if (d.Get("end", 0) = 1)
            PanelExtras.Finish(store, p, res, d)
        return reason
    }

    static Evict(store, p) {
        old := p.results.RemoveAt(1)
        p.resultRows -= old["rows"].Length
        store.Charge(p, -(PanelCheck.Cost(old["title"]) + PanelCheck.Cost(old["columns"]) + PanelCheck.Cost(old["summary"]) + PanelExtras.RowsCost(old["rows"])))
        store.Emit(p, Map("op", "result_removed", "id", old["id"]))
    }

    ; Cada linha de resultado e cobrada (e devolvida) como 16 B + o custo da lista.
    static RowsCost(rows) {
        n := 0
        for r in rows
            n += 16 + PanelCheck.Cost(r)
        return n
    }

    static Rows(store, p, d) {
        reason := PanelExtras.Find(p, d, &res)
        if (reason != "")
            return reason
        return PanelExtras.AddRows(store, p, res, d.Get("rows", ""))
    }

    static AddRows(store, p, res, rows) {
        reason := PanelCheck.ResultRows(rows, res["colCount"])
        if (reason != "")
            return reason
        if (p.resultRows + rows.Length > store.MaxResultRows) {
            res["truncated"] := true
            store.Limit(p, "results", "Limite de " store.MaxResultRows " linhas somadas dos resultados atingido; linhas novas descartadas.")
            return ""
        }
        cost := PanelExtras.RowsCost(rows)
        if !store.CanCharge(p, cost) {
            res["truncated"] := true
            store.Limit(p, "results", "Limite de memória do painel atingido; linhas novas descartadas.")
            return ""
        }
        p.resultRows += rows.Length
        for r in rows
            res["rows"].Push(r)
        store.Charge(p, cost)
        PanelExtras.Announce(store, p, res)
        return ""
    }

    static End(store, p, d) {
        reason := PanelExtras.Find(p, d, &res)
        if (reason = "")
            PanelExtras.Finish(store, p, res, d)
        return reason
    }

    static Finish(store, p, res, d) {
        res["ended"] := true
        res["summary"] := PanelCheck.Display(d, "summary", 500)
        store.Charge(p, PanelCheck.Cost(res["summary"]))
        PanelExtras.Announce(store, p, res)
    }

    static Info(res) => Map("id", res["id"], "title", res["title"], "row_count", res["rows"].Length,
        "summary", res["summary"], "incompleto", Jsn.Bool(res["incompleto"]), "truncated", Jsn.Bool(res["truncated"]))

    static Announce(store, p, res) {
        store.Emit(p, Map("op", "result", "result", PanelExtras.Info(res)))
    }

    static ResultList(p) {
        out := []
        for r in p.results {
            out.Push(Map("id", r["id"], "title", r["title"], "columns", r["columns"], "status_column", r["status_column"],
                "rows", r["rows"], "summary", r["summary"], "incompleto", Jsn.Bool(r["incompleto"]), "truncated", Jsn.Bool(r["truncated"])))
        }
        return out
    }

    ; ---------------------------------------------------------------- perguntas

    static Prompt(store, p, d) {
        id := d.Get("id", "")
        if (!PanelCheck.IsStr(id) || !RegExMatch(id, PanelExtras.PromptIdRe))
            return "id inválido"
        if (d.Get("kind", "") != "confirm")
            return "tipo de pergunta inválido"
        prompt := PanelExtras.PromptFields(d, id)
        if !IsObject(prompt)
            return d.Has("message") ? "texto acima do limite" : "mensagem ausente"
        if p.promptSeen.Has(id)
            return "pergunta repetida"
        if (p.prompts.Length >= PanelStore.MaxPrompts) {
            PanelExtras.AutoDecline(store, p, id)
            return "perguntas pendentes demais"
        }
        if (p.promptSeen.Count >= PanelExtras.MaxSeen)
            return "perguntas demais na execução"
        if !store.CanCharge(p, PanelCheck.Cost(prompt)) {
            store.Limit(p, "prompts", "Limite de memória do painel atingido; pergunta descartada.")
            return ""
        }
        store.Charge(p, PanelCheck.Cost(prompt))
        p.promptSeen[id] := true
        p.prompts.Push(prompt)
        store.Emit(p, Map("op", "prompt", "prompt", prompt))
        return ""
    }

    ; O SDK recebe answer:false, mas so ate N vezes por execucao (depois descarta em silencio).
    static AutoDecline(store, p, id) {
        if (p.autoDeclines >= PanelExtras.MaxAutoDeclines)
            return
        p.autoDeclines += 1
        store.Send(p.botId, "prompt_reply", Map("prompt_id", id, "answer", Jsn.Bool(false)))
    }

    ; Campos da pergunta dentro dos limites, ou "" se faltar a mensagem ou passar do limite.
    static PromptFields(d, id) {
        limits := Map("title", 80, "message", 1000, "ok_label", 30, "cancel_label", 30)
        out := Map("id", id)
        for name, cap in limits {
            v := d.Get(name, "")
            if (v != "" && (!PanelCheck.IsStr(v) || StrLen(v) > cap))
                return ""
            if (v != "")
                out[name] := v
        }
        return out.Has("message") ? out : ""
    }

    ; ---------------------------------------------------------------- ACK

    static Ack(store, p, d) {
        id := d.Get("id", "")
        ok := d.Get("ok", "")
        data := d.Get("data", "")
        err := d.Get("error", "")
        if (Type(id) != "Integer" || id < 1 || Type(ok) != "Integer" || (ok != 0 && ok != 1))
            return "ACK inválido"
        if (data != "" && (Type(data) != "Map" || StrLen(Jsn.Dump(data)) > PanelExtras.MaxAckData))
            return "ACK inválido"
        if (err != "" && !PanelCheck.IsStr(err))
            return "ACK inválido"
        if !p.acks.Has(id)
            return ""
        cb := p.acks[id]
        p.acks.Delete(id)
        PanelExtras.Call(cb, Map("ok", ok = 1, "data", data, "error", Str.Truncate(err, PanelExtras.MaxAckError)))
        return ""
    }

    static Call(cb, ack) {
        try cb(ack)
    }

    ; ---------------------------------------------------------------- fim da sessao

    static Close(store, p) {
        for r in p.results {
            if !r["ended"] {
                r["incompleto"] := true
                PanelExtras.Announce(store, p, r)
            }
        }
        while (p.prompts.Length > 0) {
            q := p.prompts.RemoveAt(1)
            store.Charge(p, -PanelCheck.Cost(q))
            store.Emit(p, Map("op", "prompt_closed", "id", q["id"]))
        }
        acks := p.acks
        p.acks := Map()
        for id, cb in acks
            PanelExtras.Call(cb, Map("ok", false, "data", "", "error", "A sessão terminou.", "ended", true))
    }
}
