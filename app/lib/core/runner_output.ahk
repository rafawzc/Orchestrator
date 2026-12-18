#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\protocol.ahk"
; Parte do Runner: leitura nao bloqueante do pipe, montagem de linhas e protocolo ORCH_*.

class RunnerOutput {
    __New(runner) {
        this.m := runner
    }

    ; ---------------------------------------------------------------- saida do bot

    ReadOutput(r, alive) {
        total := 0
        while (total < Runner.MaxBytesPerTick || !alive) {  ; processo morto: drena tudo antes de finalizar
            n := r.proc.Read(this.m.chunk)
            if (n = 0)
                break
            total += n
            this.Feed(r, this.m.chunk, n)
        }
        if (!alive && r.lineLen > 0)
            this.EmitLine(r)  ; ultima linha sem quebra
    }

    ; Acumula bytes ate achar o fim da linha (ate 64 KB; o excesso da mesma linha e descartado).
    Feed(r, buf, n) {
        p := buf.Ptr
        rem := n
        while (rem > 0) {
            q := DllCall("msvcrt\memchr", "ptr", p, "int", 10, "uptr", rem, "cdecl ptr")
            seg := q ? (q - p + 1) : rem
            room := Runner.MaxLineBytes - r.lineLen
            copy := Min(seg, Max(room, 0))
            if (copy > 0) {
                DllCall("RtlMoveMemory", "ptr", r.line.Ptr + r.lineLen, "ptr", p, "uptr", copy)
                r.lineLen += copy
            }
            if (copy < seg)
                r.trunc := true
            if q
                this.EmitLine(r)
            p += seg
            rem -= seg
        }
    }

    EmitLine(r) {
        len := r.lineLen
        while (len > 0 && (NumGet(r.line, len - 1, "UChar") = 10 || NumGet(r.line, len - 1, "UChar") = 13))
            len -= 1
        trunc := r.trunc
        if trunc
            len := Protocol.TrimPartialRune(r.line.Ptr, len)
        text := Protocol.Decode(r.line.Ptr, len)
        r.lineLen := 0
        r.trunc := false
        if trunc
            text .= " …[linha truncada]"
        if (Trim(text) != "")
            this.Handle(r, text)
    }

    Entry(r, level, text, source) => Map("bot_id", r.exec["bot_id"], "execution_id", r.exec["id"], "level", level,
        "message", text, "source", source, "ts", this.m.nowIso != "" ? this.m.nowIso : Tempo.Iso(Tempo.Epoch()))

    ; Aplica uma linha do bot (protocolo ORCH_*); linhas de texto viram log.
    Handle(r, line) {
        msg := Protocol.Parse(line)
        kind := msg["kind"]
        entry := this.Entry(r, msg.Get("level", ""), msg.Get("text", ""), "bot")
        switch kind {
            case "heartbeat":
                r.lastBeat := A_TickCount
                r.lastBeatIso := entry["ts"]
                r.beatAlerted := false
                return
            case "panel", "panelInvalid":
                this.OnPanel(r, msg)
                return
            case "state":
                err := msg["hasValue"] ? this.m.st.SetBotState(r.exec["bot_id"], msg["key"], msg["value"]) : "estado: JSON inválido"
                if (err = "")
                    return
                entry["level"] := "WARN"
                entry["source"] := "orchestrator"
                entry["message"] := "ORCH_STATE_SET ignorado: " err
                r.batch.Push(entry)
                return
            case "items", "itemsFailed":
                warn := this.CountItems(r, kind, msg["count"])
                if (warn != "") {
                    entry["level"] := "WARN"
                    entry["source"] := "orchestrator"
                    entry["message"] := warn
                    r.batch.Push(entry)
                }
                return
            case "done":
                this.OnDone(r, msg)
                entry["level"] := "INFO"
                entry["source"] := "orchestrator"
                entry["message"] := "Bot avisou que terminou" (msg["text"] != "" ? ": " msg["text"] : "")
                r.batch.Push(entry)
                return
            case "log":
                entry["source"] := "sdk"
        }
        this.LimitLogs(r, entry)
    }

    ; ORCH_UI/RESULT/PROMPT/ACK vao so para o painel (dado real, em memoria). O que nao der para aplicar
    ; vira UM aviso fixo por tipo e execucao, sem o conteudo.
    OnPanel(r, msg) {
        if !this.PanelRateOk(r) {
            this.WarnPanelOnce(r, "rate", "Linhas do painel acima do limite por segundo; o excedente é descartado")
            return
        }
        reason := IsObject(this.m.panels) ? this.m.panels.Handle(r.exec["bot_id"], r.exec["id"], msg) : "painel indisponível"
        if (reason != "")
            this.WarnPanelOnce(r, msg["panel"], "ORCH_" StrUpper(msg["panel"]) " inválido: " reason)
    }

    ; Linhas do painel nao passam pelo LimitLogs: teto por execucao e por segundo.
    PanelRateOk(r) {
        tick := A_TickCount
        if (tick - r.panelWindow >= 1000) {
            r.panelWindow := tick
            r.panelLines := 0
        }
        r.panelLines += 1
        return r.panelLines <= Runner.MaxPanelLinesPerSec
    }

    WarnPanelOnce(r, key, text) {
        if r.panelWarned.Has(key)
            return
        r.panelWarned[key] := true
        r.batch.Push(this.Entry(r, "WARN", text, "orchestrator"))
    }

    ; Soma itens respeitando o teto por execucao. Devolve o aviso (so na primeira vez) ou "".
    CountItems(r, kind, count) {
        capped := false
        if (kind = "items") {
            capped := r.items + count > Protocol.MaxItemsPerRun
            r.items := capped ? Protocol.MaxItemsPerRun : r.items + count
        } else {
            capped := r.itemsFailed + count > Protocol.MaxItemsPerRun
            r.itemsFailed := capped ? Protocol.MaxItemsPerRun : r.itemsFailed + count
        }
        r.progressDirty := true
        firstCap := capped && !r.itemsCapped
        r.itemsCapped := r.itemsCapped || capped
        return firstCap ? "Contagem de itens limitada a " Protocol.MaxItemsPerRun " por execução" : ""
    }

    ; Impede que um bot tagarela encha o armazenamento: depois do limite avisa uma vez e
    ; descarta o texto (o protocolo ORCH_* continua valendo).
    LimitLogs(r, entry) {
        if (r.logCount < this.m.maxLogs) {
            r.logCount += 1
            r.batch.Push(entry)
            return
        }
        if r.logLimitHit
            return
        r.logLimitHit := true
        entry["level"] := "WARN"
        entry["source"] := "orchestrator"
        entry["message"] := "limite de logs atingido: o restante da saída de texto será descartado"
        r.batch.Push(entry)
    }

    OnDone(r, msg) {
        if IsObject(r.doneSignal)
            return
        r.doneSignal := msg
        if r.bot["close_on_done"]
            r.doneAt := A_TickCount + this.m.cfg.DoneGraceSec * 1000
    }

    FlushBatch(r) {
        r.lastFlush := A_TickCount
        if (r.batch.Length > 0) {
            batch := r.batch
            r.batch := []
            for l in this.m.st.AddLogs(batch)
                this.m.pub.Publish("log", l)
        }
        if r.progressDirty {
            r.progressDirty := false
            this.m.pub.Publish("progress", Map("bot_id", r.exec["bot_id"], "execution_id", r.exec["id"],
                "items", r.items, "items_failed", r.itemsFailed))
        }
    }
}
