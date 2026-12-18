#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\redact.ahk"
#Include "%A_LineFile%\..\daystat.ahk"
#Include "%A_LineFile%\..\store_io.ahk"
#Include "%A_LineFile%\..\store_state.ahk"
#Include "%A_LineFile%\..\store_lists.ahk"
; Guarda logs, execucoes, alertas e resumos em arquivos JSON dentro de data\.
; Detalhes vivem pouco (padrao 24 h); resumos diarios, 7 dias. Todo texto que entra
; passa pela mascara de dados pessoais (Redact). Datas em RFC 3339 (UTC).
;
; Entidades sao Maps com as mesmas chaves JSON da versao Go. Booleanos ficam como
; 0/1 por dentro e viram JSON true/false so na saida (ver Alerts()).

class Store {
    static MaxMessage := 2000
    static MaxNote := 500
    static MaxTitle := 200
    static MaxDetail := 500
    static StateMaxValueBytes := 4096
    static StateMaxKeys := 50
    static StateMaxKeyLen := 100
    static DefaultExecLimit := 200
    static MaxExecLimit := 1000
    static SensitiveKey := "i)senha|password|passwd|pwd|token|secret|chave|api.?key|cpf|cnpj|cartao|card|credencial|cookie"
    static StatusRunning := "running"

    ; opts: dir, detailTtlSec, statsDays e, opcionais, now (epoch), logf, debounceMs, maxLogs.
    __New(opts) {
        this.dir := opts.dir
        this.detailTtl := opts.detailTtlSec
        this.statsDays := opts.statsDays
        this.now := opts.HasOwnProp("now") ? opts.now : (() => Tempo.Epoch())
        this.logfFn := opts.HasOwnProp("logf") ? opts.logf : 0
        this.debounceMs := opts.HasOwnProp("debounceMs") ? opts.debounceMs : 1000
        this.maxLogs := opts.HasOwnProp("maxLogs") ? opts.maxLogs : 20000

        this.nextId := 1
        this.nextLogId := 1
        this.logList := []
        this.execs := Map()
        this.alertList := []
        this.statMap := Map()
        this.chainRunList := []
        this.stateMap := Map()

        this.dirty := Map()
        this.pending := []
        this.timerFn := ObjBindMethod(this, "OnTimer")
        this.timerSet := false
        this.closed := false
        this.dropped := 0
        this.errs := Map()
        this.errSeq := 0
        this.io := StoreIO(this)

        Fs.EnsureDir(this.dir "\logs")
        this.io.Load()
        this.io.LoadLogs()
        for l in this.logList
            this.nextLogId := Max(this.nextLogId, l["id"] + 1)
        this.PruneMemory()
        this.MarkAllDirty()
        this.Flush()
        this.io.PruneFiles()
    }

    Log(text) {
        if this.logfFn
            (this.logfFn)(text)
    }

    NowIso() => Tempo.Iso(this.now.Call())

    ; ---------------------------------------------------------------- ids

    NewId() {
        v := this.nextId
        this.nextId += 1
        this.dirty["meta.json"] := true
        return v
    }

    NewLogId() {
        v := this.nextLogId
        this.nextLogId += 1
        this.dirty["meta.json"] := true
        return v
    }

    CleanText(text, n) => Str.Truncate(Redact.Text(text), n)

    ; ---------------------------------------------------------------- logs

    ; Mascara, numera e guarda as linhas. items: Maps com bot_id, execution_id, level,
    ; message, source e ts (opcional). Devolve as linhas guardadas.
    AddLogs(items) {
        out := []
        if (items.Length = 0)
            return out
        old := Critical("On")
        hour := Tempo.HourKey(this.now.Call())
        for it in items {
            entry := Map()
            entry["id"] := this.NewLogId()
            entry["ts"] := it.Has("ts") && it["ts"] != "" ? it["ts"] : this.NowIso()
            entry["bot_id"] := it["bot_id"]
            entry["execution_id"] := it.Get("execution_id", 0)
            entry["level"] := Store.NormalizeLevel(it.Get("level", ""))
            entry["message"] := Str.Truncate(Redact.Text(it.Get("message", "")), Store.MaxMessage)
            entry["source"] := it.Get("source", "")
            out.Push(entry)
            this.logList.Push(entry)
            this.pending.Push([hour, entry])
        }
        over := this.logList.Length - this.maxLogs
        if (over > Max(this.maxLogs // 10, 0))
            this.logList.RemoveAt(1, over)
        this.Schedule()
        Critical(old)
        return out
    }

    static NormalizeLevel(level) {
        switch StrUpper(Trim(level)) {
            case "DEBUG":
                return "DEBUG"
            case "WARN", "WARNING":
                return "WARN"
            case "ERROR", "ERRO", "FATAL":
                return "ERROR"
        }
        return "INFO"
    }

    ; q: Map com bot, execution, level, q (texto), since (id) e limit. Ordem cronologica.
    Logs(q := "") {
        if !IsObject(q)
            q := Map()
        limit := q.Get("limit", 0)
        if (limit <= 0 || limit > 2000)
            limit := 500
        bot := q.Get("bot", "")
        execId := q.Get("execution", 0)
        level := StrUpper(Trim(q.Get("level", "")))
        text := StrLower(Trim(q.Get("q", "")))
        since := q.Get("since", 0)
        out := []
        i := this.logList.Length
        while (i >= 1 && out.Length < limit) {
            l := this.logList[i]
            i -= 1
            if (l["id"] <= since)
                break
            if ((bot != "" && l["bot_id"] != bot) || (execId != 0 && l["execution_id"] != execId))
                continue
            if (level != "" && l["level"] != level)
                continue
            if (text != "" && !InStr(l["message"], text))
                continue
            out.Push(l)
        }
        rev := []
        loop out.Length
            rev.Push(out[out.Length - A_Index + 1])
        return rev
    }

    ; ---------------------------------------------------------------- execucoes

    ; e: Map com bot_id, bot_name, trigger e, opcionalmente, chain_run_id. Devolve copia.
    StartExecution(e) {
        old := Critical("On")
        x := Map()
        x["id"] := this.NewId()
        x["bot_id"] := e["bot_id"]
        x["bot_name"] := e.Get("bot_name", "")
        x["trigger"] := e.Get("trigger", "manual")
        if (e.Get("chain_run_id", "") != "")
            x["chain_run_id"] := e["chain_run_id"]
        x["status"] := e.Get("status", "") != "" ? e["status"] : Store.StatusRunning
        x["started_at"] := e.Get("started_at", "") != "" ? e["started_at"] : this.NowIso()
        x["duration_ms"] := 0
        x["pid"] := 0
        x["items"] := 0
        x["items_failed"] := 0
        x["minutes_saved"] := 0.0
        this.SetNote(x, e.Get("note", ""))
        this.execs[x["id"]] := x
        this.MarkDirty("executions.json")
        Critical(old)
        return x.Clone()
    }

    SetNote(x, note) {
        note := this.CleanText(note, Store.MaxNote)
        if (note != "")
            x["note"] := note
        else if x.Has("note")
            x.Delete("note")
    }

    ; Aplica fn sobre uma copia (fn altera o Map recebido) e guarda o resultado.
    UpdateExecution(id, fn) {
        old := Critical("On")
        if !this.execs.Has(id) {
            Critical(old)
            return ""
        }
        x := this.execs[id].Clone()
        fn(x)
        this.SetNote(x, x.Get("note", ""))
        this.execs[id] := x
        this.MarkDirty("executions.json")
        Critical(old)
        return x.Clone()
    }

    ; Grava o estado final e soma no resumo do dia em que a execucao comecou.
    FinishExecution(e) {
        old := Critical("On")
        x := e.Clone()
        if !x.Has("ended_at")
            x["ended_at"] := this.NowIso()
        this.SetNote(x, x.Get("note", ""))
        this.execs[x["id"]] := x
        this.AddStat(x)
        this.MarkDirty("executions.json", "stats.json")
        Critical(old)
    }

    AddStat(x) {
        epoch := Tempo.FromIso(x["started_at"])
        day := Tempo.DayKey(epoch < 0 ? this.now.Call() : epoch)
        if !this.statMap.Has(day)
            this.statMap[day] := Map()
        byBot := this.statMap[day]
        bot := x["bot_id"]
        byBot[bot] := DayStat.Add(byBot.Has(bot) ? byBot[bot] : DayStat.Zero(), DayStat.Of(x))
    }

    Execution(id) => this.execs.Has(id) ? this.execs[id].Clone() : ""

    ; Mais recentes primeiro.
    Executions(botId := "", limit := 0) {
        if (limit <= 0)
            limit := Store.DefaultExecLimit
        limit := Min(limit, Store.MaxExecLimit)
        all := []
        for id, e in this.execs {
            if (botId = "" || e["bot_id"] = botId)
                all.Push(e)
        }
        out := []
        i := all.Length
        while (i >= 1 && out.Length < limit) {
            out.Push(all[i].Clone())
            i -= 1
        }
        return out
    }

    LastExecution(botId) {
        list := this.Executions(botId, 1)
        return list.Length ? list[1] : ""
    }

    ; Copia do resumo dia -> bot -> DayStat.
    Stats() => Util.Clone(this.statMap)

    ; ---------------------------------------------------------------- alertas e cadeias
    ; A logica fica em store_lists.ahk; aqui so a fachada.

    RaiseAlert(a) => StoreLists.RaiseAlert(this, a)
    Alerts() => StoreLists.Alerts(this)
    AckAlert(id) => StoreLists.AckAlert(this, id)
    SaveChainRun(c) => StoreLists.SaveChainRun(this, c)
    ChainRuns(chainId := "", limit := 0) => StoreLists.ChainRuns(this, chainId, limit)

    ; ---------------------------------------------------------------- estado dos bots e retencao
    ; A logica fica em store_state.ahk; aqui so a fachada.

    SetBotState(botId, key, value, rawLen := 0) => StoreState.Set(this, botId, key, value, rawLen)
    BotState(botId) => StoreState.Get(this, botId)

    ; Apaga detalhes mais velhos que a retencao e resumos alem dos dias configurados.
    Prune() {
        old := Critical("On")
        try {
            this.PruneMemory()
            this.MarkAllDirty()
        } finally {
            Critical(old)
        }
        this.io.PruneFiles()
    }

    PruneMemory() => StoreState.PruneMemory(this)

    static MaskJson(v) => StoreState.MaskJson(v)

    static Keys(m) {
        out := []
        for k in m
            out.Push(k)
        return out
    }

    ; ---------------------------------------------------------------- persistencia

    MarkDirty(names*) {
        for n in names
            this.dirty[n] := true
        this.Schedule()
    }

    MarkAllDirty() {
        for n in StoreIO.JsonFiles
            this.dirty[n] := true
    }

    Schedule() {
        if (this.closed || this.timerSet)
            return
        this.timerSet := true
        SetTimer(this.timerFn, -this.debounceMs)
    }

    OnTimer() {
        this.timerSet := false
        this.Flush()
    }

    Flush() => this.io.Flush()

    PersistError() {
        last := ""
        seq := 0
        for name, e in this.errs {
            if (e["seq"] > seq) {
                seq := e["seq"]
                last := e["msg"]
            }
        }
        return last
    }

    ; Grava tudo o que esta pendente e para o timer.
    Close() {
        this.closed := true
        if this.timerSet {
            SetTimer(this.timerFn, 0)
            this.timerSet := false
        }
        this.MarkAllDirty()
        this.Flush()
    }
}
