#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Parte do Store: alertas e execucoes de cadeia.

class StoreLists {
    static RaiseAlert(s, a) {
        old := Critical("On")
        x := Map()
        x["id"] := s.NewId()
        x["ts"] := s.NowIso()
        x["bot_id"] := a.Get("bot_id", "")
        x["kind"] := a.Get("kind", "")
        x["title"] := s.CleanText(a.Get("title", ""), Store.MaxTitle)
        x["detail"] := s.CleanText(a.Get("detail", ""), Store.MaxDetail)
        x["acked"] := 0
        s.alertList.Push(x)
        s.MarkDirty("alerts.json")
        Critical(old)
        return StoreLists.AlertOut(x)
    }

    ; Booleano de saida: JSON true/false (por dentro e 0/1).
    static AlertOut(a) {
        out := a.Clone()
        out["acked"] := Jsn.Bool(a["acked"])
        return out
    }

    ; Mais recentes primeiro.
    static Alerts(s) {
        out := []
        i := s.alertList.Length
        while (i >= 1) {
            out.Push(StoreLists.AlertOut(s.alertList[i]))
            i -= 1
        }
        return out
    }

    ; Marca um alerta (id > 0) ou todos (id = 0) como vistos.
    static AckAlert(s, id) {
        for a in s.alertList {
            if (id = 0 || a["id"] = id)
                a["acked"] := 1
        }
        s.MarkDirty("alerts.json")
    }

    static SaveChainRun(s, c) {
        old := Critical("On")
        x := Util.Clone(c)
        if x.Has("error")
            x["error"] := s.CleanText(x["error"], Store.MaxNote)
        found := false
        for i, o in s.chainRunList {
            if (o["id"] = x["id"]) {
                s.chainRunList[i] := x
                found := true
                break
            }
        }
        if !found
            s.chainRunList.Push(x)
        s.MarkDirty("chain_runs.json")
        Critical(old)
    }

    ; Mais recentes primeiro.
    static ChainRuns(s, chainId, limit) {
        out := []
        i := s.chainRunList.Length
        while (i >= 1 && (limit <= 0 || out.Length < limit)) {
            r := s.chainRunList[i]
            if (chainId = "" || r["chain_id"] = chainId)
                out.Push(Util.Clone(r))
            i -= 1
        }
        return out
    }
}
