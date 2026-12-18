#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\daystat.ahk"
; Painel de ganho a partir dos resumos diarios (porte de web/overview.go).

class Overview {
    ; stats: dia -> bot -> DayStat; list: bots; now: epoch. Devolve o Map da API.
    static Build(stats, list, days, hourlyCost, now) {
        if (days <= 0)
            days := 7
        keys := []
        loop days
            keys.Push(Tempo.DayKey(now, A_Index - days))
        todayKey := keys[days]
        ov := Map("days", [], "today", DayStat.Zero(), "week", DayStat.Zero(), "hourly_cost", hourlyCost)
        known := Map()
        perBot := Map()
        for b in list {
            known[b["id"]] := b
            Overview.GetBot(perBot, known, b["id"], days)
        }
        previous := DayStat.Zero()
        for i, day in keys {
            total := DayStat.Zero()
            if stats.Has(day) {
                for id, st in stats[day] {
                    total := DayStat.Add(total, st)
                    g := Overview.GetBot(perBot, known, id, days)
                    g["week"] := DayStat.Add(g["week"], st)
                    g["trend"][i] := st["minutes_measured"] + st["minutes_estimated"]
                    if (day = todayKey)
                        g["today"] := st
                }
            }
            point := Util.Clone(total)
            point["day"] := day
            ov["days"].Push(point)
            ov["week"] := DayStat.Add(ov["week"], total)
            if (day = todayKey)
                ov["today"] := total
            else
                previous := DayStat.Add(previous, total)
        }
        ov["gain_mode"] := DayStat.GainMode(ov["week"])
        ov["previous_avg"] := DayStat.Average(previous, days - 1)
        bots := []
        for id, g in perBot {
            if (g["week"]["runs"] > 0) {
                g["success_rate"] := g["week"]["success"] / g["week"]["runs"]
                g["avg_runtime_ms"] := g["week"]["runtime_ms"] // g["week"]["runs"]
            }
            g["gain_mode"] := DayStat.GainMode(g["week"])
            bots.Push(g)
        }
        ov["bots"] := Util.Sorted(bots, (a, b) => Overview.CompareGain(a, b))
        ov["insights"] := Overview.Insights(ov, list)
        return ov
    }

    static CompareGain(a, b) {
        ga := a["week"]["minutes_measured"] + a["week"]["minutes_estimated"]
        gb := b["week"]["minutes_measured"] + b["week"]["minutes_estimated"]
        if (ga != gb)
            return gb > ga ? 1 : -1
        return StrCompare(a["name"], b["name"], true)
    }

    static GetBot(perBot, known, id, days) {
        if perBot.Has(id)
            return perBot[id]
        g := Map("id", id, "name", known.Has(id) ? known[id]["name"] : id, "week", DayStat.Zero(), "today", DayStat.Zero(),
            "success_rate", 0.0, "avg_runtime_ms", 0, "minutes_per_item", 0, "minutes_saved", 0, "trend", [], "gain_mode", "")
        loop days
            g["trend"].Push(0.0)
        if known.Has(id) {
            g["minutes_per_item"] := known[id]["minutes_per_item"]
            g["minutes_saved"] := known[id]["minutes_saved"]
        }
        perBot[id] := g
        return g
    }

    ; Avisos curtos e acionaveis para o topo do painel.
    static Insights(ov, list) {
        out := []
        for g in ov["bots"] {
            failed := g["today"]["failed"] + g["today"]["timeout"]
            if (failed >= 2)
                out.Push(g["name"] " falhou " failed " vezes hoje.")
            if (g["week"]["runs"] >= 3 && g["success_rate"] < 0.7)
                out.Push(g["name"] " teve só " Format("{:.0f}", g["success_rate"] * 100) "% de sucesso nos últimos 7 dias.")
        }
        noGain := 0
        estimated := 0
        for b in list {
            if (b["minutes_saved"] = 0 && b["minutes_per_item"] = 0)
                noGain += 1
            else if (b["minutes_per_item"] = 0)
                estimated += 1
        }
        if (noGain > 0)
            out.Push(noGain " bot(s) sem ganho configurado: ajuste em Bots → Ganho.")
        if (estimated > 0)
            out.Push(estimated " bot(s) usam ganho estimado por execução. Para ganho real, configure minutos por item e use OrchItems() no bot.")
        return out
    }
}
