#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Persistencia do Store: JSONs com escrita atomica e logs JSONL por hora.

class StoreIO {
    static JsonFiles := ["executions.json", "alerts.json", "stats.json", "chain_runs.json", "bot_state.json", "meta.json"]
    static MaxPendingLogs := 10000
    static CorruptSuffix := ".corrompido"

    __New(store) {
        this.s := store
        this.dump := (v) => Jsn.Dump(v)  ; serializador das linhas de log (trocavel nos testes)
    }

    ; ---------------------------------------------------------------- leitura

    ; Le name; arquivo corrompido vira name.corrompido e comeca-se do zero.
    LoadJson(name, default) {
        path := this.s.dir "\" name
        text := Fs.ReadText(path)
        if (Trim(text) = "")
            return default
        try {
            return Jsn.Load(text)
        } catch as e {
            this.s.Log(name " corrompido, guardado como " name StoreIO.CorruptSuffix ": " e.Message)
            try FileMove(path, path StoreIO.CorruptSuffix, 1)
            return default
        }
    }

    Load() {
        s := this.s
        meta := this.LoadMap("meta.json")
        s.statMap := StoreIO.CleanStats(this.LoadMap("stats.json"))
        for e in this.LoadArray("executions.json") {
            if !StoreIO.ValidExec(e)
                continue
            try {
                if (e["status"] = Store.StatusRunning) {
                    e["status"] := "interrupted"
                    e["note"] := "orquestrador foi fechado durante a execução"
                    s.AddStat(e)
                }
                s.execs[e["id"]] := e
            } catch as err {
                s.Log("execução ignorada em executions.json: " err.Message)
            }
        }
        for a in this.LoadArray("alerts.json") {
            if StoreIO.ValidAlert(a)
                s.alertList.Push(a)
        }
        for c in this.LoadArray("chain_runs.json") {
            if !StoreIO.ValidChainRun(c)
                continue
            if (c["status"] = Store.StatusRunning)
                c["status"] := "interrupted"
            s.chainRunList.Push(c)
        }
        s.stateMap := StoreIO.CleanState(this.LoadMap("bot_state.json"))
        nextId := StoreIO.Count(meta, "next_id")
        nextLog := StoreIO.Count(meta, "next_log_id")
        if (nextLog = 0)  ; meta antigo so tinha next_id (contador unico)
            nextLog := nextId
        s.nextLogId := Max(nextLog, 1)
        maxId := nextId - 1
        for id, e in s.execs
            maxId := Max(maxId, id)
        for a in s.alertList
            maxId := Max(maxId, a["id"])
        s.nextId := Max(maxId + 1, 1)
    }

    ; ---------------------------------------------------------------- validacao do que vem do disco
    ; JSON valido com formato errado nunca pode derrubar a inicializacao: itens ruins sao pulados.

    static IsStr(m, key) => m.Has(key) && Type(m[key]) = "String"
    static IsInt(m, key) => m.Has(key) && Type(m[key]) = "Integer"
    static Count(m, key) => StoreIO.IsInt(m, key) && m[key] > 0 ? m[key] : 0
    static ValidTime(m, key) => StoreIO.IsStr(m, key) && Tempo.FromIso(m[key]) >= 0

    static ValidExec(e) => Type(e) = "Map" && StoreIO.IsInt(e, "id") && e["id"] > 0 && StoreIO.IsStr(e, "bot_id")
        && StoreIO.IsStr(e, "status") && StoreIO.ValidTime(e, "started_at")

    static ValidAlert(a) => Type(a) = "Map" && StoreIO.IsInt(a, "id") && StoreIO.ValidTime(a, "ts")
        && StoreIO.IsStr(a, "bot_id") && StoreIO.IsStr(a, "kind") && StoreIO.IsStr(a, "title") && StoreIO.IsStr(a, "detail")

    static ValidChainRun(c) => Type(c) = "Map" && StoreIO.IsStr(c, "id") && StoreIO.IsStr(c, "chain_id")
        && StoreIO.IsStr(c, "status") && StoreIO.ValidTime(c, "started_at") && c.Has("steps") && Type(c["steps"]) = "Array"

    static ValidLog(l) => Type(l) = "Map" && StoreIO.IsInt(l, "id") && StoreIO.ValidTime(l, "ts")
        && StoreIO.IsStr(l, "bot_id") && StoreIO.IsStr(l, "message")

    ; dia -> bot -> DayStat, reconstruido com DayStat.Add (so numeros); o que nao servir e descartado.
    static CleanStats(raw) {
        out := Map()
        for day, bots in raw {
            if (Type(bots) != "Map" || !RegExMatch(day, "^\d{4}-\d\d-\d\d$"))
                continue
            for bot, st in bots {
                try {
                    if (Type(st) != "Map")
                        continue
                    clean := DayStat.Add(DayStat.Zero(), st)
                    if !out.Has(day)
                        out[day] := Map()
                    out[day][bot] := clean
                }
            }
        }
        return out
    }

    static CleanState(raw) {
        out := Map()
        for bot, vals in raw {
            if (Type(vals) != "Map")
                continue
            for key, entry in vals {
                if (Type(entry) != "Map" || !entry.Has("value") || !StoreIO.ValidTime(entry, "updated_at"))
                    continue
                if !out.Has(bot)
                    out[bot] := Map()
                out[bot][key] := entry
            }
        }
        return out
    }

    LoadArray(name) {
        v := this.LoadJson(name, [])
        return Type(v) = "Array" ? v : []
    }

    LoadMap(name) {
        v := this.LoadJson(name, Map())
        return Type(v) = "Map" ? v : Map()
    }

    LoadLogs() {
        s := this.s
        names := ""
        loop files s.dir "\logs\*.jsonl", "F"
            names .= A_LoopFileName "`n"
        names := Sort(RTrim(names, "`n"))
        cutoff := s.now.Call() - s.detailTtl
        for name in StrSplit(names, "`n") {
            if (name = "")
                continue
            try text := FileRead(s.dir "\logs\" name, "UTF-8")
            catch as e {
                s.Log("lendo " name ": " e.Message)
                continue
            }
            loop parse text, "`n", "`r" {
                if (A_LoopField = "")
                    continue
                try {
                    l := Jsn.Load(A_LoopField)
                    if (StoreIO.ValidLog(l) && Tempo.FromIso(l["ts"]) > cutoff)
                        s.logList.Push(l)
                }
            }
        }
        over := s.logList.Length - s.maxLogs
        if (over > 0)
            s.logList.RemoveAt(1, over)
    }

    ; ---------------------------------------------------------------- gravacao

    Snapshot(name) {
        s := this.s
        switch name {
            case "executions.json":
                list := []
                for id, e in s.execs
                    list.Push(e)
                return Jsn.Dump(list)
            case "alerts.json":
                return Jsn.Dump(s.alertList)
            case "stats.json":
                return Jsn.Dump(s.statMap)
            case "chain_runs.json":
                return Jsn.Dump(s.chainRunList)
            case "bot_state.json":
                return Jsn.Dump(s.stateMap)
            case "meta.json":
                return Jsn.Dump(Map("next_id", s.nextId, "next_log_id", s.nextLogId))
        }
        throw Error("arquivo desconhecido " name)
    }

    SetErr(name, err) {
        s := this.s
        if (err = "") {
            if s.errs.Has(name)
                s.errs.Delete(name)
            return
        }
        s.errSeq += 1
        msg := "gravando " name ": " err
        changed := !s.errs.Has(name) || s.errs[name]["msg"] != msg
        s.errs[name] := Map("msg", msg, "seq", s.errSeq)
        if changed
            s.Log(msg)
    }

    ; Grava o que esta pendente (JSONs sujos e linhas de log). Devolve o primeiro erro ("" se tudo ok).
    Flush() {
        s := this.s
        old := Critical("On")
        names := s.dirty
        batch := s.pending
        s.dirty := Map()
        s.pending := []
        first := ""
        failed := []
        for name in names {
            try {
                Fs.WriteAtomic(s.dir "\" name, this.Snapshot(name))
                this.SetErr(name, "")
            } catch as e {
                this.SetErr(name, e.Message)
                failed.Push(name)
                first := first != "" ? first : e.Message
            }
        }
        next := this.WriteLogs(batch, &logErr)
        first := first != "" ? first : logErr
        if (failed.Length > 0 || next <= batch.Length)
            this.Requeue(failed, batch, next)
        Critical(old)
        return first
    }

    ; Escreve as linhas por arquivo de hora. Devolve o indice da primeira linha nao gravada
    ; (batch.Length + 1 se todas foram).
    WriteLogs(batch, &err) {
        err := ""
        i := 1
        while (i <= batch.Length) {
            hour := batch[i][1]
            text := ""
            j := i
            try {
                while (j <= batch.Length && batch[j][1] = hour) {
                    text .= this.dump.Call(batch[j][2]) "`n"
                    j += 1
                }
                f := FileOpen(this.s.dir "\logs\" hour ".jsonl", "a", "UTF-8-RAW")
                if !IsObject(f)
                    throw OSError(A_LastError, "abrindo log")
                f.Write(text)
                f.Close()
            } catch as e {
                err := e.Message
                this.SetErr("logs", err)
                return i
            }
            i := j
        }
        this.SetErr("logs", "")
        this.SetErr("logs (descartes)", "")
        return i
    }

    ; Devolve ao inicio da fila o que nao foi gravado; passando de MaxPendingLogs, descarta os mais antigos.
    Requeue(names, batch, next) {
        s := this.s
        for n in names
            s.dirty[n] := true
        if (next <= batch.Length) {
            merged := []
            i := next
            while (i <= batch.Length) {
                merged.Push(batch[i])
                i += 1
            }
            for p in s.pending
                merged.Push(p)
            over := merged.Length - StoreIO.MaxPendingLogs
            if (over > 0) {
                merged.RemoveAt(1, over)
                s.dropped += over
                this.SetErr("logs (descartes)", s.dropped " linhas de log descartadas por falha de disco")
            }
            s.pending := merged
        }
        s.Schedule()
    }

    ; ---------------------------------------------------------------- limpeza

    ; Apaga logs por hora vencidos e arquivos .corrompido antigos.
    PruneFiles() {
        s := this.s
        cutoff := s.now.Call() - s.detailTtl
        names := []
        loop files s.dir "\logs\*.jsonl", "F"
            names.Push(A_LoopFileName)
        for name in names {
            base := RegExReplace(name, "\.jsonl$")
            if !RegExMatch(base, "^(\d{4})(\d\d)(\d\d)-(\d\d)$", &m)
                continue
            hourEpoch := DateDiff(m[1] m[2] m[3] m[4] "0000", Tempo.Origin, "S") - Tempo.LocalOffset()
            if (hourEpoch + 3600 < cutoff) {
                try FileDelete(s.dir "\logs\" name)
                catch as e
                    s.Log("apagando " name ": " e.Message)
            }
        }
        corrupt := []
        loop files s.dir "\*" StoreIO.CorruptSuffix, "F"
            corrupt.Push(A_LoopFilePath)
        for path in corrupt {
            if (s.now.Call() - Tempo.FileEpoch(path) > s.detailTtl)
                try FileDelete(path)
        }
    }
}
