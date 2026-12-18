#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\protocol.ahk"
#Include "%A_LineFile%\..\proc.ahk"
#Include "%A_LineFile%\..\runner_cmd.ahk"
#Include "%A_LineFile%\..\handoff.ahk"
#Include "%A_LineFile%\..\store.ahk"
#Include "%A_LineFile%\..\runner_output.ahk"
#Include "%A_LineFile%\..\runner_send.ahk"
; Inicia, acompanha e encerra os processos dos bots (porte de internal/runner).
;
; Tudo roda na thread do AHK: um SetTimer de ~100 ms (Pump) le o pipe de cada bot sem
; bloquear, monta linhas inteiras (ate 64 KB), aplica o protocolo ORCH_* e finaliza a
; execucao quando o processo termina.

class NullPublisher {
    Publish(kind, data) {
    }
}

; Estado de uma execucao em andamento.
class BotRun {
    __New(bot) {
        this.bot := bot
        this.exec := ""
        this.proc := ""
        this.startTick := 0
        this.lastBeat := 0
        this.lastBeatIso := ""
        this.beatAlerted := false
        this.items := 0
        this.itemsFailed := 0
        this.stopReq := false
        this.timedOut := false
        this.logCount := 0
        this.logLimitHit := false
        this.itemsCapped := false
        this.doneSignal := ""
        this.doneAt := 0
        this.forceAt := 0
        this.finished := false
        this.saved := false
        this.errCount := 0
        this.onFinish := []
        this.panelWarned := Map()
        this.panelWindow := 0
        this.panelLines := 0
        this.hasStdin := false
        this.outq := []
        this.outBytes := 0
        this.nextCmdId := 1
        this.graceAt := 0
        this.batch := []
        this.lastFlush := A_TickCount
        this.progressDirty := false
        this.line := Buffer(Runner.MaxLineBytes + 16)
        this.lineLen := 0
        this.trunc := false
    }
}

class Runner {
    static FlushEveryMs := 300
    static FlushMaxLines := 50
    static StopGraceMs := 3000
    static ShutdownGraceMs := 5000
    static MaxLineBytes := 65536
    static MaxBytesPerTick := 1048576
    static PumpMs := 100
    static MaxPanelLinesPerSec := 3000

    ; lookup(id) devolve o bot (Map) ou "". pub tem Publish(kind, data).
    __New(cfg, store, pub, lookup) {
        this.cfg := cfg
        this.st := store
        this.pub := pub
        this.lookup := lookup
        this.maxLogs := 20000
        this.runs := Map()
        this.stopping := false
        this.pumpFn := ObjBindMethod(this, "Pump")
        this.timerOn := false
        this.chunk := Buffer(65536)
        this.nowIso := ""
        this.lastWatch := 0
        this.ahkFn := () => RunnerCmd.FindAhk(this.cfg)
        this.Logf := 0
        this.panels := ""   ; PanelStore (opcional): recebe ORCH_UI/RESULT/PROMPT/ACK de bots com ui
        this.out := RunnerOutput(this)
        this.sender := RunnerSend(this)
        this.ConfigFor := (botId) => Map()   ; valores efetivos (com segredos) do bot; pode lancar
        this.MissingFor := (botId) => []     ; rotulos de obrigatorios sem valor
    }

    ; Ids em execucao -> execucao (com itens ao vivo).
    Running() {
        out := Map()
        for id, r in this.runs {
            e := r.exec.Clone()
            e["items"] := r.items
            e["items_failed"] := r.itemsFailed
            out[id] := e
        }
        return out
    }

    ; ISO do ultimo ORCH_HEARTBEAT ("" se nunca enviou).
    LastBeat(botId) => this.runs.Has(botId) ? this.runs[botId].lastBeatIso : ""

    AhkPath() => this.ahkFn.Call()

    ; Inicia o bot e devolve a execucao. onFinish (opcional, em opt) e chamado com a execucao
    ; final. Lanca RunnerError ("unknown", "already", "shutting" ou "infra").
    Start(botId, opt := "") {
        if !IsObject(opt)
            opt := {}
        bot := this.lookup.Call(botId)
        if !IsObject(bot)
            throw RunnerError("unknown", "bot não encontrado")
        if this.stopping
            throw RunnerError("shutting", "o orquestrador está encerrando")
        if this.runs.Has(botId)
            throw RunnerError("already", "o bot já está em execução")
        missing := this.MissingFor.Call(botId)
        if (missing.Length > 0) {
            names := ""
            for label in missing
                names .= (names != "" ? ", " : "") label
            throw RunnerError("config_missing", "faltam configurações obrigatórias: " names)
        }
        r := BotRun(bot)
        trigger := opt.HasOwnProp("trigger") && opt.trigger != "" ? opt.trigger : "manual"
        start := Map("bot_id", bot["id"], "bot_name", bot["name"], "trigger", trigger)
        if (opt.HasOwnProp("chainRunId") && opt.chainRunId != "")
            start["chain_run_id"] := opt.chainRunId
        r.exec := this.st.StartExecution(start)
        if opt.HasOwnProp("onFinish")
            r.onFinish.Push(opt.onFinish)
        this.runs[botId] := r
        try {
            this.Spawn(r, opt)
        } catch as e {
            this.runs.Delete(botId)
            r.finished := true
            msg := e is RunnerError ? e.Message : "erro ao iniciar o bot"
            if !(e is RunnerError)
                this.Debug("spawn " botId ": " e.Message)
            this.FailToStart(r.exec, msg)
            failure := RunnerError("infra", msg)
            failure.execId := r.exec["id"]
            throw failure
        }
        if (IsObject(this.panels) && bot.Has("ui") && Type(bot["ui"]) = "Map")
            this.panels.Begin(botId, r.exec["id"], bot["ui"])
        if (r.hasStdin && !this.SendConfig(r)) {
            this.ForceStop(botId)  ; sem a configuracao o bot nao pode rodar
            failure := RunnerError("infra", "não foi possível enviar a configuração ao bot")
            failure.execId := r.exec["id"]
            throw failure
        }
        return r.exec.Clone()
    }

    Spawn(r, opt) {
        bot := r.bot
        e := r.exec
        argv := RunnerCmd.Command(bot, this.ahkFn.Call())
        try {
            dirs := Handoff.For(this.cfg.HandoffDir, bot["id"])
        } catch as err {
            this.Debug("pastas de troca " bot["id"] ": " err.Message)
            throw RunnerError("infra", "não foi possível preparar as pastas de troca do bot")
        }
        out := opt.HasOwnProp("outputDir") && opt.outputDir != "" ? opt.outputDir : dirs["outbox"]
        env := Map("ORCHESTRATOR_BOT_ID", bot["id"], "ORCHESTRATOR_EXECUTION_ID", String(e["id"]),
            "ORCHESTRATOR_CHAIN_RUN_ID", e.Get("chain_run_id", ""), "ORCHESTRATOR_ROOT", this.cfg.Root,
            "ORCHESTRATOR_INPUT_DIR", dirs["inbox"], "ORCHESTRATOR_OUTPUT_DIR", out,
            "ORCHESTRATOR_DONE_DIR", dirs["done"], "ORCHESTRATOR_ERROR_DIR", dirs["error"], "PYTHONUNBUFFERED", "1")
        try {
            r.hasStdin := bot.Get("protocol", 1) = 2
            child := Proc.Spawn(argv, bot["path"], env, r.hasStdin)
        } catch as err {
            this.Debug("abrindo o processo do bot " bot["id"] ": " err.Message)
            throw RunnerError("infra", "não foi possível abrir o processo (" RegExReplace(err.Message, "[\r\n].*") ")")
        }
        r.proc := child
        r.startTick := A_TickCount
        pid := child.pid
        updated := this.st.UpdateExecution(e["id"], (x) => x["pid"] := pid)
        r.exec := IsObject(updated) ? updated : e
        this.LogRun(r.exec, "INFO", "Iniciado (PID " pid ", origem: " r.exec["trigger"] ")")
        if (child.jobError != "") {
            this.Debug("job object do bot " bot["id"] ": " child.jobError)
            this.LogRun(r.exec, "WARN", "O bot não ficou preso ao orquestrador: se o orquestrador cair, ele pode continuar rodando")
        }
        this.pub.Publish("execution", r.exec)
        this.EnsureTimer()
    }

    FailToStart(e, msg) {
        x := e.Clone()
        x["status"] := "infra_error"
        x["note"] := msg
        x["ended_at"] := this.st.NowIso()
        x["duration_ms"] := 0
        this.LogRun(x, "ERROR", "Não iniciou: " msg)
        this.st.FinishExecution(x)
        saved := this.st.Execution(x["id"])
        if IsObject(saved)
            x := saved
        a := this.st.RaiseAlert(Map("bot_id", x["bot_id"], "kind", "infra", "title", x["bot_name"] " não iniciou", "detail", msg))
        this.pub.Publish("alert", a)
        this.pub.Publish("execution", x)
    }

    ; Pede para o bot fechar. Protocolo 2: manda "shutdown" e espera 5 s; depois (ou sem canal) fecha as
    ; janelas e, 3 s depois, forca. Um segundo Stop pula a espera.
    Stop(botId, reason := "operador") {
        if !this.runs.Has(botId)
            throw RunnerError("not_running", "o bot não está em execução")
        r := this.runs[botId]
        r.stopReq := true
        this.LogRun(r.exec, "WARN", "Parada pedida pelo operador")
        if (r.hasStdin && !r.graceAt && !r.forceAt && this.TryShutdown(r, reason)) {
            r.graceAt := A_TickCount + Runner.ShutdownGraceMs
            this.EnsureTimer()
            return
        }
        this.Terminate(r)
    }

    TryShutdown(r, reason) {
        try {
            this.sender.Send(r, "shutdown", "", Map("reason", reason))
            return true
        }
        return false
    }

    Terminate(r) {
        if (r.finished || r.forceAt)
            return
        r.graceAt := 0
        r.proc.CloseWindows()
        r.forceAt := A_TickCount + Runner.StopGraceMs
        this.EnsureTimer()
    }

    ; Encerramento imediato da arvore do bot (gancho panels.Kill). Devolve false se nao esta rodando.
    ForceStop(botId) {
        if !this.runs.Has(botId)
            return false
        r := this.runs[botId]
        r.stopReq := true
        r.graceAt := 0
        this.LogRun(r.exec, "WARN", "Encerramento forçado")
        return !!r.proc.Kill()
    }

    ; Cancela um comando ainda nao escrito no pipe (execId confere que e a mesma execucao). Devolve true se saiu da fila.
    CancelQueued(botId, id, execId) {
        if (!this.runs.Has(botId) || this.runs[botId].exec["id"] != execId)
            return false
        return this.sender.Cancel(this.runs[botId], id)
    }

    ; Execucao em andamento do bot ("" se nao ha).
    ExecId(botId) => this.runs.Has(botId) ? this.runs[botId].exec["id"] : ""

    ; Envia um comando ao stdin do bot. Devolve o id; lanca RunnerError (ver RunnerSend).
    Send(botId, cmd, name, args) {
        if !this.runs.Has(botId)
            throw RunnerError("not_running", "o bot não está em execução")
        return this.sender.Send(this.runs[botId], cmd, name, args)
    }

    ; Primeira linha do stdin: config com os valores do bot. Devolve false se nao deu para montar ou enviar
    ; (o chamador nao deixa o bot rodar sem configuracao). O log nao carrega a causa (pode citar valores).
    SendConfig(r) {
        botId := r.bot["id"]
        try {
            values := this.ConfigFor.Call(botId)
            id := this.sender.Send(r, "config", "", Map("values", values))
        } catch {
            this.LogRun(r.exec, "ERROR", "Não foi possível enviar a configuração ao bot")
            return false
        }
        if IsObject(this.panels)
            this.panels.ExpectAck(botId, id, (ack) => this.ConfigAcked(r, ack))
        return true
    }

    ConfigAcked(r, ack) {
        if (!ack["ok"] && !ack.Has("ended"))
            this.LogRun(r.exec, "WARN", "O bot recusou a configuração")
    }

    ; Para (se estiver rodando) e inicia de novo; cb(exec, erro) e chamado ao terminar
    ; (erro e "" ou RunnerError, kind "timeout" se o bot nao fechou a tempo).
    Restart(botId, cb) {
        state := { answered: false }
        answer := (exec, err) => this.AnswerOnce(state, cb, exec, err)
        startAgain := (*) => this.RestartStart(botId, answer)
        if !this.runs.Has(botId) {
            startAgain()
            return
        }
        this.runs[botId].onFinish.Push(startAgain)
        try this.Stop(botId)
        SetTimer(() => answer("", RunnerError("timeout", "o bot não fechou a tempo")), -(Runner.ShutdownGraceMs + Runner.StopGraceMs + 5000))
    }

    AnswerOnce(state, cb, exec, err) {
        if state.answered
            return
        state.answered := true
        cb(exec, err)
    }

    RestartStart(botId, answer) {
        try {
            answer(this.Start(botId, { trigger: "restart" }), "")
        } catch as e {
            answer("", e)
        }
    }

    ; Encerra todos os bots (usado ao fechar o orquestrador); nao aceita novas execucoes.
    StopAll() {
        this.stopping := true
        for id in Store.Keys(this.runs) {
            try this.Stop(id, "encerrando")
        }
    }

    ; ---------------------------------------------------------------- timer

    EnsureTimer() {
        if this.timerOn
            return
        this.timerOn := true
        SetTimer(this.pumpFn, Runner.PumpMs)
    }

    Pump() {
        Critical "On"
        tick := A_TickCount
        this.nowIso := Tempo.Iso(Tempo.Epoch())
        for id in Store.Keys(this.runs) {
            if !this.runs.Has(id)
                continue
            r := this.runs[id]
            try {
                this.PumpRun(r, tick)
            } catch as err {
                this.PumpFailed(r, err)
            }
        }
        if (tick - this.lastWatch >= 1000) {
            this.lastWatch := tick
            try {
                this.Watch()
            } catch as err {
                this.Debug("vigia: " err.Message)
            }
        }
        if (this.runs.Count = 0) {
            SetTimer(this.pumpFn, 0)
            this.timerOn := false
        }
    }

    ; Um erro numa execucao nao pode parar as outras. Depois de 3 erros seguidos o bot e
    ; encerrado a forca e a execucao e finalizada.
    PumpFailed(r, err) {
        r.errCount += 1
        this.Debug("execução " r.exec["id"] " (" r.bot["id"] "): " err.Message " em " err.What)
        if (r.errCount < 3 || r.finished)
            return
        try r.proc.Kill()
        this.Finish(r)
    }

    PumpRun(r, tick) {
        alive := r.proc.Alive()
        if (r.hasStdin && alive)
            this.sender.Drain(r)
        this.out.ReadOutput(r, alive)
        if (alive && r.graceAt && tick >= r.graceAt)
            this.Terminate(r)
        if (r.doneAt && tick >= r.doneAt) {
            r.doneAt := 0
            this.Terminate(r)
        }
        if (alive && r.forceAt && tick >= r.forceAt) {
            r.forceAt := tick + 600000
            if !r.proc.Kill()
                this.LogRun(r.exec, "WARN", "Não foi possível forçar o encerramento")
        }
        if (r.batch.Length >= Runner.FlushMaxLines || tick - r.lastFlush >= Runner.FlushEveryMs)
            this.out.FlushBatch(r)
        if !alive
            this.Finish(r)
    }

    ; Verifica tempo limite e falta de sinal (chamado a cada ~1 s pelo Pump).
    Watch() {
        tick := A_TickCount
        tolerance := this.cfg.HeartbeatToleranceSec * 1000
        for id in Store.Keys(this.runs) {
            r := this.runs[id]
            limit := r.bot["timeout_seconds"] * 1000
            if (limit > 0 && !r.timedOut && !r.stopReq && !r.finished && tick - r.startTick > limit) {
                r.timedOut := true
                this.LogRun(r.exec, "ERROR", "Tempo limite de " RunnerCmd.FormatDuration(limit) " atingido; encerrando")
                this.Terminate(r)
            }
            if (r.lastBeat && !r.beatAlerted && tick - r.lastBeat > tolerance) {
                r.beatAlerted := true
                a := this.st.RaiseAlert(Map("bot_id", r.exec["bot_id"], "kind", "heartbeat", "title", r.exec["bot_name"] " sem sinal de vida",
                    "detail", "Nenhum heartbeat há mais de " RunnerCmd.FormatDuration(tolerance)))
                this.pub.Publish("alert", a)
            }
        }
    }

    ; ---------------------------------------------------------------- fim da execucao

    Outcome(r, code) {
        if IsObject(r.doneSignal)
            return r.doneSignal["doneOk"] ? "success" : "failed"
        if r.timedOut
            return "timeout"
        if r.stopReq
            return "stopped"
        return code = 0 ? "success" : "failed"
    }

    ; Sempre tira a execucao de runs, fecha os handles e avisa quem espera (onFinish), mesmo
    ; que algo falhe no meio (store, publicador...).
    Finish(r) {
        if r.finished
            return
        r.finished := true
        e := r.exec
        try {
            e := this.FinishBody(r)
        } catch as err {
            this.Debug("finalizando a execução " r.exec["id"] ": " err.Message " em " err.What)
            if !r.saved {
                e := r.exec.Clone()
                e["status"] := "failed"
                e["note"] := "erro interno ao finalizar a execução"
                try this.st.FinishExecution(e)
            }
        } finally {
            if IsObject(this.panels)
                try this.panels.End(r.bot["id"], r.exec["id"], e.Get("status", ""))
            this.runs.Delete(r.bot["id"])
            this.sender.Wipe(r)
            try r.proc.Close()
            for cb in r.onFinish {
                try cb(e)
            }
        }
    }

    FinishBody(r) {
        this.out.FlushBatch(r)
        code := r.proc.ExitCode()
        e := r.exec.Clone()
        e["items"] := r.items
        e["items_failed"] := r.itemsFailed
        e["ended_at"] := this.st.NowIso()
        e["duration_ms"] := A_TickCount - r.startTick
        e["exit_code"] := code
        e["status"] := this.Outcome(r, code)
        if (IsObject(r.doneSignal) && r.doneSignal["text"] != "")
            e["note"] := r.doneSignal["text"]
        gain := RunnerCmd.Gain(r.bot, e)
        e["minutes_saved"] := gain[1]
        if (gain[2] != "")
            e["gain_kind"] := gain[2]
        this.st.FinishExecution(e)
        r.saved := true
        saved := this.st.Execution(e["id"])
        if IsObject(saved)
            e := saved
        msg := "Finalizado: " RunnerCmd.StatusLabel(e["status"]) " em " RunnerCmd.FormatDuration(e["duration_ms"])
        if (e["items"] > 0)
            msg .= ", " e["items"] " itens"
        level := "INFO"
        if (e["status"] != "success" && e["status"] != "stopped") {
            level := "ERROR"
            a := this.st.RaiseAlert(Map("bot_id", e["bot_id"], "kind", e["status"], "title", e["bot_name"] ": " RunnerCmd.StatusLabel(e["status"]),
                "detail", "Código de saída " code " após " RunnerCmd.FormatDuration(e["duration_ms"])))
            this.pub.Publish("alert", a)
        }
        this.LogRun(e, level, msg)
        this.pub.Publish("execution", e)
        return e
    }

    LogRun(e, level, msg) {
        entry := Map("bot_id", e["bot_id"], "execution_id", e["id"], "level", level, "message", msg, "source", "orchestrator")
        for l in this.st.AddLogs([entry])
            this.pub.Publish("log", l)
    }

    Debug(text) {
        if this.Logf
            (this.Logf)(Redact.Text(text))
    }
}
