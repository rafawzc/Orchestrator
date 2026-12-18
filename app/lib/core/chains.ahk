#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\handoff.ahk"
#Include "%A_LineFile%\..\runner.ahk"
; Guarda e executa cadeias de bots (A -> B -> C): a saida (outbox) de cada passo e a
; pasta de entrada (inbox) do proximo. Porte de internal/chains, so que dirigido por
; eventos: cada passo, ao terminar, dispara o proximo (nao ha threads).

class ChainError extends Error {
    ; kind: "invalid" (400), "not_found" (404), "duplicate" (409), "already" (409),
    ; "panel" (422), "closed" (503) ou "internal" (500).
    __New(kind, msg) {
        super.__New(msg)
        this.kind := kind
    }
}

class Chains {
    static MaxNameLen := 80
    static MaxSteps := 50

    ; exists(botId) confere os passos (0 = nao confere). hasUi(botId) diz se o bot tem painel
    ; (ui): esses bots nao entram em cadeia (0 = nao confere).
    __New(cfg, store, runner, pub, exists := 0, hasUi := 0) {
        this.file := cfg.ConfigDir "\chains.json"
        this.handoffDir := cfg.HandoffDir
        this.st := store
        this.runner := runner
        this.pub := pub
        this.exists := exists
        this.hasUi := hasUi
        this.items := []
        this.active := Map()
        this.closed := false
        text := Fs.ReadText(this.file)
        if (Trim(text) = "")
            return
        doc := Jsn.Load(text)
        if (Type(doc) = "Map" && doc.Has("chains") && Type(doc["chains"]) = "Array") {
            for c in doc["chains"] {
                if (Type(c) = "Map" && c.Has("id") && c.Has("name") && c.Has("steps"))
                    this.items.Push(Chains.Normalize(c))
            }
        }
    }

    static Normalize(c) {
        out := Map("id", c["id"], "name", c["name"], "steps", [], "stop_on_error", c.Has("stop_on_error") && c["stop_on_error"] ? 1 : 0)
        for s in c["steps"]
            out["steps"].Push(String(s))
        return out
    }

    ; Formato da API (booleano de verdade).
    static Out(c) {
        out := Util.Clone(c)
        out["stop_on_error"] := Jsn.Bool(c["stop_on_error"])
        return out
    }

    ; Impede que novas cadeias e novos passos comecem.
    Close() {
        this.closed := true
    }

    List() {
        out := []
        for c in this.items
            out.Push(Chains.Out(c))
        return out
    }

    Get(id) {
        raw := this.Raw(id)
        return IsObject(raw) ? Chains.Out(raw) : ""
    }

    ; Copia interna (stop_on_error como 0/1).
    Raw(id) {
        for c in this.items {
            if (c["id"] = id)
                return Util.Clone(c)
        }
        return ""
    }

    ; Confere nome, tamanho e se todos os passos sao bots conhecidos. Devolve "" ou a mensagem.
    Validate(c) {
        name := c["name"]
        if (name = "" || StrLen(name) > Chains.MaxNameLen)
            return "Nome da cadeia deve ter de 1 a " Chains.MaxNameLen " caracteres."
        if (c["steps"].Length = 0 || c["steps"].Length > Chains.MaxSteps)
            return "A cadeia precisa de 1 a " Chains.MaxSteps " bots."
        for id in c["steps"] {
            if (this.exists && !this.exists.Call(id))
                return "A cadeia usa um bot que não existe."
        }
        return ""
    }

    ; Bot com painel (ui) e interativo: nao roda sem operador, entao nao entra em cadeia.
    CheckNoPanel(steps) {
        if !this.hasUi
            return
        for id in steps {
            if this.hasUi.Call(id)
                throw ChainError("panel", "O bot " id " tem painel e não pode entrar em cadeias.")
        }
    }

    ; Cria (id vazio) ou atualiza uma cadeia. Nomes sao unicos (sem diferenciar maiusculas).
    ; c: Map com name, steps e stop_on_error. Lanca ChainError.
    Save(c) {
        x := Chains.Normalize(Map("id", c.Get("id", ""), "name", Trim(c["name"]), "steps", c["steps"], "stop_on_error", c.Get("stop_on_error", 0)))
        msg := this.Validate(x)
        if (msg != "")
            throw ChainError("invalid", msg)
        this.CheckNoPanel(x["steps"])
        for other in this.items {
            if (other["id"] != x["id"] && StrLower(other["name"]) = StrLower(x["name"]))
                throw ChainError("duplicate", "Já existe uma cadeia com esse nome.")
        }
        next := []
        if (x["id"] = "") {
            x["id"] := Util.NewId("c")
            for o in this.items
                next.Push(o)
            next.Push(x)
        } else {
            found := false
            for o in this.items {
                if (o["id"] = x["id"]) {
                    next.Push(x)
                    found := true
                } else {
                    next.Push(o)
                }
            }
            if !found
                throw ChainError("not_found", "Cadeia não encontrada.")
        }
        this.Persist(next)
        this.items := next
        return Chains.Out(x)
    }

    Delete(id) {
        next := []
        for c in this.items {
            if (c["id"] != id)
                next.Push(c)
        }
        if (next.Length = this.items.Length)
            throw ChainError("not_found", "Cadeia não encontrada.")
        this.Persist(next)
        this.items := next
    }

    Persist(list) {
        out := []
        for c in list
            out.Push(Chains.Out(c))
        try Fs.WriteAtomic(this.file, JSON.stringify(Map("chains", out)))
        catch as e
            throw ChainError("internal", "não foi possível gravar chains.json: " e.Message)
    }

    ; ---------------------------------------------------------------- execucao

    ; Inicia a cadeia em segundo plano e devolve o registro inicial da execucao.
    Run(id) {
        chain := this.Raw(id)
        if !IsObject(chain)
            throw ChainError("not_found", "Cadeia não encontrada.")
        if this.closed
            throw ChainError("closed", "O orquestrador está encerrando.")
        if this.active.Has(id)
            throw ChainError("already", "Esta cadeia já está rodando.")
        this.CheckNoPanel(chain["steps"])
        this.active[id] := true
        steps := []
        for b in chain["steps"]
            steps.Push(Map("bot_id", b, "execution_id", 0, "status", "pending", "duration_ms", 0))
        rec := Map("id", Util.NewId("r"), "chain_id", chain["id"], "chain_name", chain["name"], "status", "running",
            "started_at", this.st.NowIso(), "steps", steps)
        this.SaveRun(rec)
        state := { chain: chain, rec: rec, next: 1, failed: false, stopped: false }
        snapshot := Util.Clone(rec)
        SetTimer(() => this.Advance(state), -1)
        return snapshot
    }

    SaveRun(rec) {
        cp := Util.Clone(rec)
        this.st.SaveChainRun(cp)
        this.pub.Publish("chain", cp)
    }

    ; Roda os passos em ordem, um de cada vez. Um passo parado (pelo operador ou pelo
    ; encerramento) encerra a cadeia, mesmo sem stop_on_error.
    Advance(state) {
        rec := state.rec
        steps := state.chain["steps"]
        stopOnError := state.chain["stop_on_error"] ? true : false
        while (state.next <= steps.Length) {
            i := state.next
            state.next += 1
            if (state.stopped || (state.failed && stopOnError) || this.closed) {
                if this.closed
                    state.stopped := true
                rec["steps"][i]["status"] := "skipped"
                continue
            }
            outDir := ""
            if (i < steps.Length) {
                try outDir := Handoff.For(this.handoffDir, steps[i + 1])["inbox"]
            }
            rec["steps"][i]["status"] := "running"
            this.SaveRun(rec)
            opt := { trigger: "cadeia " state.chain["name"], chainRunId: rec["id"], outputDir: outDir,
                onFinish: this.OnStepDone.Bind(this, state, i) }
            try {
                exec := this.runner.Start(steps[i], opt)
            } catch as e {
                rec["steps"][i]["status"] := "infra_error"
                if (e is RunnerError && e.HasOwnProp("execId"))
                    rec["steps"][i]["execution_id"] := e.execId
                if !rec.Has("error")
                    rec["error"] := steps[i] ": " e.Message
                state.failed := true
                state.stopped := e is RunnerError && e.kind = "shutting"
                this.SaveRun(rec)
                continue
            }
            rec["steps"][i]["execution_id"] := exec["id"]
            return  ; espera o passo terminar (OnStepDone continua)
        }
        this.FinishRun(state)
    }

    OnStepDone(state, i, final) {
        rec := state.rec
        step := rec["steps"][i]
        step["status"] := final["status"]
        step["duration_ms"] := final.Get("duration_ms", 0)
        botId := state.chain["steps"][i]
        switch final["status"] {
            case "success":
            case "stopped":
                state.stopped := true
                if !rec.Has("error")
                    rec["error"] := botId " foi parado"
            default:
                state.failed := true
                if !rec.Has("error")
                    rec["error"] := botId " terminou com " final["status"]
        }
        this.SaveRun(rec)
        this.Advance(state)
    }

    FinishRun(state) {
        rec := state.rec
        rec["ended_at"] := this.st.NowIso()
        rec["status"] := state.stopped ? "stopped" : state.failed ? "failed" : "success"
        this.SaveRun(rec)
        this.active.Delete(state.chain["id"])
    }
}
