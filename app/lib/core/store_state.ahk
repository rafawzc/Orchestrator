#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\redact.ahk"
; Parte do Store: estado dos bots (ORCH_STATE_SET) e retencao dos detalhes em memoria.

class StoreState {
    ; Guarda um valor (ja convertido de JSON) do bot depois de mascarar todas as strings,
    ; numeros e nomes de campos. Devolve "" ou o motivo da recusa. rawLen e o tamanho do
    ; JSON original (0 = desconhecido).
    static Set(s, botId, key, value, rawLen := 0) {
        if (rawLen > Store.StateMaxValueBytes)
            return "estado: valor acima de 4 KB"
        clean := StoreState.MaskJson(value)
        try {
            if (StrLen(Jsn.Dump([clean])) - 2 > Store.StateMaxValueBytes)
                return "estado: valor acima de 4 KB"
        } catch {
            return "estado: JSON inválido"
        }
        key := Str.Truncate(Redact.Text(key), Store.StateMaxKeyLen)
        old := Critical("On")
        try {
            if !s.stateMap.Has(botId)
                s.stateMap[botId] := Map()
            cur := s.stateMap[botId]
            if (!cur.Has(key) && cur.Count >= Store.StateMaxKeys)
                return "estado: limite de 50 chaves por bot"
            cur[key] := Map("value", clean, "updated_at", s.NowIso())
            s.MarkDirty("bot_state.json")
        } finally {
            Critical(old)
        }
        return ""
    }

    ; Mascara recursivamente; o valor sob chave sensivel e trocado por inteiro.
    static MaskJson(v) {
        switch Type(v) {
            case "String":
                return Redact.Text(v)
            case "Integer", "Float":
                txt := String(v)
                masked := Redact.Text(txt)
                return masked != txt ? masked : v
            case "Array":
                out := []
                for e in v
                    out.Push(StoreState.MaskJson(e))
                return out
            case "Map":
                out := Map()
                for k, e in v {
                    if RegExMatch(k, Store.SensitiveKey)
                        out[Redact.Text(k)] := "[segredo]"
                    else
                        out[Redact.Text(k)] := StoreState.MaskJson(e)
                }
                return out
        }
        return v
    }

    static Get(s, botId) {
        out := Map()
        if s.stateMap.Has(botId) {
            for k, e in s.stateMap[botId]
                out[k] := Util.Clone(e["value"])
        }
        return out
    }

    ; Apaga o que passou da retencao: logs, execucoes, alertas, cadeias, estado e resumos.
    static PruneMemory(s) {
        now := s.now.Call()
        cutoff := now - s.detailTtl
        keep := []
        for l in s.logList {
            if (Tempo.FromIso(l["ts"]) > cutoff)
                keep.Push(l)
        }
        s.logList := keep
        for id in Store.Keys(s.execs) {
            e := s.execs[id]
            if (e["status"] != Store.StatusRunning && Tempo.FromIso(e["started_at"]) < cutoff)
                s.execs.Delete(id)
        }
        alerts := []
        for a in s.alertList {
            if (Tempo.FromIso(a["ts"]) > cutoff)
                alerts.Push(a)
        }
        s.alertList := alerts
        runs := []
        for c in s.chainRunList {
            if (c["status"] = Store.StatusRunning || Tempo.FromIso(c["started_at"]) > cutoff)
                runs.Push(c)
        }
        s.chainRunList := runs
        for bot in Store.Keys(s.stateMap) {
            vals := s.stateMap[bot]
            for k in Store.Keys(vals) {
                if (Tempo.FromIso(vals[k]["updated_at"]) <= cutoff)
                    vals.Delete(k)
            }
            if (vals.Count = 0)
                s.stateMap.Delete(bot)
        }
        oldest := Tempo.DayKey(now, -(s.statsDays - 1))
        for day in Store.Keys(s.statMap) {
            if (StrCompare(day, oldest) < 0)
                s.statMap.Delete(day)
        }
    }
}
