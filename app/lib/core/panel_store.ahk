#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\protocol.ahk"
#Include "%A_LineFile%\..\panel_check.ahk"
#Include "%A_LineFile%\..\panel_table.ahk"
#Include "%A_LineFile%\..\panel_extras.ahk"
#Include "%A_LineFile%\..\panel_batch.ahk"
; Painel ao vivo dos bots (BOT-PANEL.md, secoes 3, 7 e 8): estado em MEMORIA por bot/execucao.
;
; Privacidade (classe B): aqui o dado e REAL, sem mascara. Nunca vai para o Store, o applog,
; notas, alertas ou eventos de log. Mensagens de aviso e Debug citam so tipo e id, nunca conteudo.

; Estado de um painel (um por bot).
class Panel {
    __New(botId, execId, ui, now) {
        this.botId := botId
        this.execId := execId
        this.created := now
        this.lastActivity := now
        this.idleSince := now
        this.seq := 0
        this.session := "starting"
        this.state := "starting"
        this.message := ""
        this.current := ""
        this.values := Map()
        this.tables := Map()
        this.log := []
        this.logMax := 300
        this.results := []
        this.resultSeen := Map()
        this.resultRows := 0
        this.prompts := []
        this.promptSeen := Map()
        this.limits := []
        this.limitSeen := Map()
        this.acks := Map()
        this.bytes := 0
        this.shutdownSent := false
        this.shutdownAt := 0
        this.killed := false
        this.autoDeclines := 0
        this.setKinds := Map()
        this.editorMax := Map()
        this.idleMinutes := 120
        this.ReadSchema(ui)
    }

    ; Le o bloco ui normalizado do bot.json: ids de "set", tabelas e tamanho do log.
    ReadSchema(ui) {
        if (Type(ui) != "Map")
            return
        minutes := ui.Get("idle_timeout_minutes", 120)
        this.idleMinutes := PanelCheck.IsNum(minutes) ? Max(minutes, 5) : 120
        widgets := ui.Get("widgets", [])
        if (Type(widgets) != "Array")
            return
        for w in widgets {
            if (Type(w) = "Map")
                this.ReadWidget(w)
        }
    }

    ReadWidget(w) {
        id := w.Get("id", "")
        kind := w.Get("type", "")
        if (!PanelCheck.IsStr(id) || id = "")
            return
        switch kind {
            case "stats":
                for it in w.Get("items", []) {
                    if (Type(it) = "Map" && PanelCheck.IsStr(it.Get("id", "")))
                        this.setKinds[it["id"]] := "text"
                }
            case "text":
                this.setKinds[id] := "text"
            case "progress":
                this.setKinds[id] := "progress"
            case "message_editor":
                this.setKinds[id] := "editor"
                this.editorMax[id] := w.Get("max_length", 5000)
            case "log":
                this.logMax := w.Get("max_lines", 300)
            case "table":
                this.ReadTable(id, w)
        }
    }

    ReadTable(id, w) {
        cols := Map()
        for c in w.Get("columns", []) {
            if (Type(c) = "Map" && PanelCheck.IsStr(c.Get("id", "")))
                cols[c["id"]] := true
        }
        key := w.Get("key", "")
        if (PanelCheck.IsStr(key) && key != "")
            this.tables[id] := PanelTable(id, key, w.Get("max_rows", 1000), cols)
    }
}

class PanelStore {
    static MaxPanelBytes := 8 * 1024 * 1024
    static MaxTotalBytes := 32 * 1024 * 1024
    static MaxAgeSec := 86400
    static ShutdownGraceSec := 60
    static DropGraceSec := 300
    static MaxRowsPerOp := 500
    static MaxPrompts := 4
    static IdleStates := Map("idle", true, "paused", true, "done", true, "error", true)
    static States := ["idle", "running", "paused", "stopping", "done", "error"]
    static Levels := ["info", "success", "warn", "error"]

    ; pub tem Publish(kind, data). Clock devolve o epoch (segundos). Sender(botId, cmd, args) entrega um
    ; comando ao stdin do bot e devolve false se nao puder (passo 2). Warn(botId, execId, texto) registra
    ; um aviso fixo (sem conteudo) no log da execucao.
    __New(pub := "") {
        this.pub := pub
        this.Clock := () => Tempo.Epoch()
        this.Sender := 0
        this.Warn := 0
        this.Kill := 0      ; (botId) => forca o encerramento do bot quando o shutdown nao foi atendido
        this.Logf := 0      ; (texto) => registro tecnico; so tipo e id, nunca conteudo
        this.panels := Map()
        this.used := 0
        this.MaxPanelBytes := PanelStore.MaxPanelBytes
        this.MaxTotalBytes := PanelStore.MaxTotalBytes
        this.MaxResultRows := 10000
    }

    Now() => this.Clock.Call()
    Has(botId) => this.panels.Has(botId)
    Session(botId) => this.panels.Has(botId) ? this.panels[botId].session : ""
    State(botId) => this.panels.Has(botId) ? this.panels[botId].state : ""
    Total() => this.used

    ; ---------------------------------------------------------------- ciclo de vida

    ; Abre o painel de uma execucao nova (substitui um painel antigo ja encerrado).
    Begin(botId, execId, ui := "") {
        if this.panels.Has(botId)
            this.Drop(botId)
        this.panels[botId] := Panel(botId, execId, ui, this.Now())
    }

    Drop(botId) {
        if !this.panels.Has(botId)
            return
        this.used -= this.panels[botId].bytes
        this.panels.Delete(botId)
    }

    ; "ok", "missing" ou "running" (sessao ainda aberta: a UI precisa encerrar antes).
    Delete(botId) {
        if !this.panels.Has(botId)
            return "missing"
        if (this.panels[botId].session != "ended")
            return "running"
        this.Drop(botId)
        return "ok"
    }

    ; O processo terminou: resultados sem fim ficam incompletos, perguntas somem, quem espera ACK recebe falha.
    End(botId, execId, status := "") {
        if !this.panels.Has(botId)
            return
        p := this.panels[botId]
        if (p.execId != execId || p.session = "ended")
            return
        PanelExtras.Close(this, p)
        p.session := "ended"
        this.Emit(p, Map("op", "session", "session", "ended", "status", status))
    }

    ; O operador mexeu no bot (comando): zera o relogio de ociosidade.
    Touch(botId) {
        if this.panels.Has(botId)
            this.panels[botId].lastActivity := this.Now()
    }

    ; ---------------------------------------------------------------- envio ao bot

    Send(botId, cmd, args) {
        if !IsObject(this.Sender)
            return false
        try {
            return !!(this.Sender)(botId, cmd, args)
        }
        return false
    }

    ; Registra quem espera o ORCH_ACK do comando id (o passo 2 usa isso). Devolve false sem painel.
    ExpectAck(botId, id, cb) {
        if !this.panels.Has(botId)
            return false
        this.panels[botId].acks[id] := cb
        return true
    }

    ; O comando nao vai mais ser esperado (tempo esgotado): descarta o registro do ACK.
    ; execId evita apagar o registro de outra execucao (os ids de comando recomecam a cada execucao).
    CancelAck(botId, id, execId := "") {
        if (this.panels.Has(botId) && (execId = "" || this.panels[botId].execId = execId))
            this.panels[botId].acks.Delete(id)
    }

    ; ---------------------------------------------------------------- manutencao

    ; Ociosidade e limite de 24 h (chamado pela manutencao periodica). Shutdown ignorado por mais de
    ; ShutdownGraceSec: o bot e forcado a sair (Kill) e, passado o prazo extra, o painel e apagado.
    Watch() {
        now := this.Now()
        for botId in this.Keys() {
            if !this.panels.Has(botId)
                continue
            p := this.panels[botId]
            age := now - p.created
            if (p.session = "ended") {
                if (age >= PanelStore.MaxAgeSec)
                    this.Drop(botId)
            } else if (age >= PanelStore.MaxAgeSec + PanelStore.DropGraceSec) {
                this.Drop(botId)
            } else if p.shutdownSent {
                this.Escalate(p, now)
            } else if (age >= PanelStore.MaxAgeSec) {
                this.Shutdown(p, "limite_24h", "Sessão encerrada: limite de 24 h")
            } else if this.IsIdle(p, now) {
                this.Shutdown(p, "ocioso", "Sessão encerrada por inatividade")
            }
        }
    }

    Escalate(p, now) {
        if (p.killed || now - p.shutdownAt < PanelStore.ShutdownGraceSec)
            return
        p.killed := true
        if IsObject(this.Kill)
            try (this.Kill)(p.botId)
    }

    Keys() {
        out := []
        for k in this.panels
            out.Push(k)
        return out
    }

    IsIdle(p, now) {
        if (p.session != "running" || !PanelStore.IdleStates.Has(p.state))
            return false
        return now - Max(p.lastActivity, p.idleSince) >= p.idleMinutes * 60
    }

    Shutdown(p, reason, text) {
        if !this.Send(p.botId, "shutdown", Map("reason", reason))
            return
        p.shutdownSent := true
        p.shutdownAt := this.Now()
        if IsObject(this.Warn)
            (this.Warn)(p.botId, p.execId, text)
    }

    ; ---------------------------------------------------------------- memoria e eventos

    CanCharge(p, delta) => delta <= 0 || (p.bytes + delta <= this.MaxPanelBytes && this.used + delta <= this.MaxTotalBytes)

    Charge(p, delta) {
        p.bytes += delta
        this.used += delta
    }

    ; Descarta uma escrita acima do limite: so um aviso por alvo.
    Limit(p, target, message) {
        if p.limitSeen.Has(target)
            return
        p.limitSeen[target] := true
        p.limits.Push(Map("target", target, "message", message))
        this.Emit(p, Map("op", "limit", "target", target, "message", message))
    }

    ForgetLimit(p, target) {
        if !p.limitSeen.Has(target)
            return
        p.limitSeen.Delete(target)
        for i, l in p.limits {
            if (l["target"] = target) {
                p.limits.RemoveAt(i)
                break
            }
        }
    }

    ; Cada operacao aplicada ganha um seq e vai para a ponte (que agrupa em lotes).
    Emit(p, op) {
        p.seq += 1
        if IsObject(this.pub)
            this.pub.Publish("panel", Map("bot_id", p.botId, "execution_id", p.execId, "seq", p.seq, "op", op))
    }

    ; ---------------------------------------------------------------- entrada do bot

    ; Aplica uma linha ja interpretada por Protocol.Parse. Devolve "" se aceitou ou um motivo FIXO
    ; (sem conteudo) para o aviso de log.
    Handle(botId, execId, msg) {
        if (msg["kind"] = "panelInvalid")
            return msg["reason"]
        if !this.panels.Has(botId)
            return "bot sem painel"
        p := this.panels[botId]
        if (p.execId != execId || p.session = "ended")
            return ""
        try {
            return this.Dispatch(p, msg["panel"], msg["data"])
        } catch as e {
            if IsObject(this.Logf)
                (this.Logf)("painel " botId ": erro interno em " e.What)  ; nunca a mensagem: pode citar conteudo
        }
        return "erro interno ao aplicar a operação"
    }

    Dispatch(p, kind, d) {
        switch kind {
            case "ui":
                return this.Ui(p, d)
            case "result":
                return PanelExtras.Result(this, p, d)
            case "prompt":
                return PanelExtras.Prompt(this, p, d)
            case "ack":
                return PanelExtras.Ack(this, p, d)
        }
        return "tipo desconhecido"
    }

    Ui(p, d) {
        op := d.Get("op", "")
        if !PanelCheck.IsStr(op)
            return "operação desconhecida"
        switch op {
            case "status":
                return this.Status(p, d)
            case "set":
                return this.SetValues(p, d)
            case "rows":
                return this.Rows(p, d)
            case "log":
                return this.AddLog(p, d)
            case "clear":
                return this.Clear(p, d)
        }
        return "operação desconhecida"
    }

    Status(p, d) {
        state := d.Get("state", "")
        if (!PanelCheck.IsStr(state) || !PanelStore.InList(PanelStore.States, state))
            return "estado inválido"
        if (p.session = "starting") {
            p.session := "running"
            this.Emit(p, Map("op", "session", "session", "running"))
        }
        if (PanelStore.IdleStates.Has(state) && !PanelStore.IdleStates.Has(p.state))
            p.idleSince := this.Now()
        p.state := state
        p.message := PanelCheck.Display(d, "message", 200)
        p.current := PanelCheck.Display(d, "current", 200)
        this.Emit(p, Map("op", "status", "state", state, "message", p.message, "current", p.current))
        return ""
    }

    static InList(list, item) {
        for x in list {
            if (x = item)
                return true
        }
        return false
    }

    SetValues(p, d) {
        vals := d.Get("values", "")
        if (Type(vals) != "Map" || vals.Count = 0)
            return "valores ausentes"
        reason := ""
        applied := Map()
        for k, v in vals {
            r := this.SetOne(p, k, v)
            if (r = "ok")
                applied[k] := p.values[k]
            else if (reason = "")
                reason := r
        }
        if (applied.Count > 0)
            this.Emit(p, Map("op", "set", "values", applied))
        return reason
    }

    ; Um valor de "set": "ok", ou o motivo de ter sido ignorado.
    SetOne(p, k, v) {
        kind := p.setKinds.Get(k, "")
        if (kind = "")
            return "chave desconhecida"
        if !PanelCheck.Value(kind, v, p.editorMax.Get(k, 5000), &out)
            return "valor inválido"
        delta := PanelCheck.EntryCost(k, out) - (p.values.Has(k) ? PanelCheck.EntryCost(k, p.values[k]) : 0)
        if !this.CanCharge(p, delta) {
            this.Limit(p, "values", "Limite de memória do painel atingido; valores novos descartados.")
            return "limite atingido"
        }
        p.values[k] := out
        this.Charge(p, delta)
        return "ok"
    }

    ; ---------------------------------------------------------------- tabelas

    Rows(p, d) {
        id := d.Get("table", "")
        if (!PanelCheck.IsStr(id) || !p.tables.Has(id))
            return "tabela desconhecida"
        t := p.tables[id]
        rows := d.Get("rows", [])
        remove := d.Get("remove", [])
        if (Type(rows) != "Array" || Type(remove) != "Array")
            return "linhas inválidas"
        if (rows.Length > PanelStore.MaxRowsPerOp || remove.Length > PanelStore.MaxRowsPerOp)
            return "linhas demais"
        removed := this.RemoveRows(p, t, remove)
        reason := ""
        applied := []
        for row in rows {
            r := this.UpsertRow(p, t, row, &cells)
            if (r = "ok")
                applied.Push(cells)
            else if (reason = "")
                reason := r
        }
        if (applied.Length > 0 || removed.Length > 0)
            this.Emit(p, Map("op", "rows", "table", id, "key", t.key, "rows", applied, "remove", removed))
        return reason = "limite atingido" ? "" : reason
    }

    RemoveRows(p, t, remove) {
        removed := []
        for key in remove {
            if !(PanelCheck.IsStr(key) || PanelCheck.IsNum(key))
                continue
            old := t.Remove(String(key))
            if !IsObject(old)
                continue
            this.Charge(p, -PanelStore.RowCost(old))
            removed.Push(String(key))
        }
        if (removed.Length > 0) {
            t.truncated := false
            this.ForgetLimit(p, t.id)
        }
        return removed
    }

    ; Mescla as colunas de uma linha na tabela. "ok" (cells = o que foi aceito) ou o motivo.
    UpsertRow(p, t, row, &cells) {
        cells := Map()
        if (Type(row) != "Map")
            return "linha inválida"
        key := row.Get(t.key, "")
        if !((PanelCheck.IsStr(key) && key != "" && PanelCheck.IsCell(key)) || PanelCheck.IsNum(key))
            return "linha sem chave"
        k := String(key)
        cells[t.key] := key
        reason := ""
        for col, v in row {
            if (col = t.key) {
                continue
            } else if (t.cols.Count > 0 && !t.cols.Has(col)) {
                reason := reason != "" ? reason : "coluna desconhecida"
            } else if !PanelCheck.IsCell(v) {
                reason := reason != "" ? reason : "valor inválido"
            } else
                cells[col] := v
        }
        r := this.StoreRow(p, t, k, cells)
        return r = "ok" ? (reason != "" ? reason : "ok") : r
    }

    StoreRow(p, t, k, cells) {
        old := t.rows.Has(k) ? t.rows[k] : ""
        if (!IsObject(old) && t.Count >= t.max) {
            t.truncated := true
            this.Limit(p, t.id, "Limite de " t.max " linhas atingido; linhas novas descartadas.")
            return "limite atingido"
        }
        merged := IsObject(old) ? Util.Clone(old) : Map()
        for col, v in cells
            merged[col] := v
        delta := PanelStore.RowCost(merged) - (IsObject(old) ? PanelStore.RowCost(old) : 0)
        if !this.CanCharge(p, delta) {
            t.truncated := true
            this.Limit(p, t.id, "Limite de memória do painel atingido; linhas novas descartadas.")
            return "limite atingido"
        }
        t.Put(k, merged)
        this.Charge(p, delta)
        return "ok"
    }

    ; Linha de tabela: conteudo + chave e indices de ordem (cobrados e devolvidos sempre por aqui).
    static RowCost(row) => PanelCheck.Cost(row) + 120
    static LogCost(entry) => 16 + PanelCheck.Cost(entry)

    ; ---------------------------------------------------------------- registro e limpeza

    AddLog(p, d) {
        level := d.Get("level", "")
        if (!PanelCheck.IsStr(level) || !PanelStore.InList(PanelStore.Levels, level))
            return "nível inválido"
        msg := d.Get("message", "")
        if (!PanelCheck.IsStr(msg) || msg = "")
            return "mensagem ausente"
        entry := Map("ts", Tempo.Iso(this.Now()), "level", level, "message", Str.Truncate(msg, 2000))
        evicted := p.log.Length >= p.logMax ? PanelStore.LogCost(p.log[1]) : 0
        delta := PanelStore.LogCost(entry) - evicted
        if !this.CanCharge(p, delta) {
            this.Limit(p, "log", "Limite de memória do painel atingido; linhas novas do registro descartadas.")
            return ""
        }
        if (evicted > 0)
            p.log.RemoveAt(1)
        p.log.Push(entry)
        this.Charge(p, delta)
        this.Emit(p, Map("op", "log", "level", level, "message", entry["message"], "ts", entry["ts"]))
        return ""
    }

    Clear(p, d) {
        target := d.Get("target", "")
        if !PanelCheck.IsStr(target)
            return "alvo inválido"
        if (target = "*") {
            for id, t in p.tables
                this.ClearTable(p, t)
            this.ClearLog(p)
            this.ClearValues(p)
        } else if (target = "log") {
            this.ClearLog(p)
        } else if p.tables.Has(target) {
            this.ClearTable(p, p.tables[target])
        } else
            return "alvo inválido"
        this.Emit(p, Map("op", "clear", "target", target))
        return ""
    }

    ClearTable(p, t) {
        for k, row in t.rows
            this.Charge(p, -PanelStore.RowCost(row))
        t.Clear()
        t.truncated := false
        this.ForgetLimit(p, t.id)
    }

    ClearLog(p) {
        for entry in p.log
            this.Charge(p, -PanelStore.LogCost(entry))
        p.log := []
        this.ForgetLimit(p, "log")
    }

    ClearValues(p) {
        for k, v in p.values
            this.Charge(p, -PanelCheck.EntryCost(k, v))
        p.values := Map()
        this.ForgetLimit(p, "values")
    }

    ; ---------------------------------------------------------------- perguntas

    ; O operador respondeu: tira a pergunta da lista. Devolve false se nao existe.
    TakePrompt(botId, promptId) {
        if !this.panels.Has(botId)
            return false
        p := this.panels[botId]
        for i, q in p.prompts {
            if (q["id"] != promptId)
                continue
            p.prompts.RemoveAt(i)
            this.Charge(p, -PanelCheck.Cost(q))
            this.Emit(p, Map("op", "prompt_closed", "id", promptId))
            return true
        }
        return false
    }

    HasPrompt(botId, promptId) {
        if !this.panels.Has(botId)
            return false
        for q in this.panels[botId].prompts {
            if (q["id"] = promptId)
                return true
        }
        return false
    }

    ; ---------------------------------------------------------------- foto

    Snapshot(botId) {
        if !this.panels.Has(botId)
            return ""
        p := this.panels[botId]
        tables := Map()
        for id, t in p.tables
            tables[id] := Map("rows", t.List(), "truncated", Jsn.Bool(t.truncated))
        return Map("bot_id", p.botId, "execution_id", p.execId, "seq", p.seq, "session", p.session, "state", p.state,
            "status", Map("message", p.message, "current", p.current), "values", Util.Clone(p.values), "tables", tables,
            "log", p.log.Clone(), "results", PanelExtras.ResultList(p), "prompts", p.prompts.Clone(), "limits", p.limits.Clone())
    }
}
