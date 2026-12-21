#Requires AutoHotkey v2.0
; Rotas /api/bots/*.

class BotRoutes {
    static MaxMinutes := 100000
    static MaxTimeoutSec := 7 * 24 * 3600

    ; Soma, por bot, os ultimos 7 dias.
    static WeekStats(stats, now) {
        out := Map()
        loop 7 {
            day := Tempo.DayKey(now, -(A_Index - 1))
            if !stats.Has(day)
                continue
            for id, st in stats[day]
                out[id] := DayStat.Add(out.Has(id) ? out[id] : DayStat.Zero(), st)
        }
        return out
    }

    ; O bot como a interface o ve: sem comando e sem caminhos absolutos.
    static View(ctx, b, running, week) {
        SplitPath(b["path"], &folder)
        entry := ""
        if (b["entry"] != "")
            SplitPath(b["entry"], &entry)
        v := Map("id", b["id"], "name", b["name"], "description", b["description"], "version", b["version"], "type", b["type"],
            "path", folder, "entry", entry, "minutes_saved", b["minutes_saved"], "minutes_per_item", b["minutes_per_item"],
            "timeout_seconds", b["timeout_seconds"], "close_on_done", Jsn.Bool(b["close_on_done"]),
            "logo", b.Get("logo", "") != "" ? b["logo"] : Jsn.Null)
        isRunning := running.Has(b["id"])
        v["running"] := Jsn.Bool(isRunning)
        v["current"] := isRunning ? running[b["id"]] : Jsn.Null
        beat := isRunning ? ctx.runner.LastBeat(b["id"]) : ""
        v["last_beat"] := beat != "" ? beat : Jsn.Null
        last := ctx.store.LastExecution(b["id"])
        v["last"] := IsObject(last) ? last : Jsn.Null
        w := Map("runs", 0, "success_rate", 0.0, "minutes", 0.0, "gain_mode", "")
        if (week.Has(b["id"]) && week[b["id"]]["runs"] > 0) {
            st := week[b["id"]]
            w := Map("runs", st["runs"], "success_rate", st["success"] / st["runs"],
                "minutes", st["minutes_measured"] + st["minutes_estimated"], "gain_mode", DayStat.GainMode(st))
        }
        v["week"] := w
        BotRoutes.AddPanelFields(ctx, v, b)
        return v
    }

    ; Campos do protocolo 2 (docs\BOT-PANEL.md, 5.6). O esquema de settings nao sai aqui.
    static AddPanelFields(ctx, v, b) {
        v["protocol"] := b["protocol"]
        v["ui"] := IsObject(b["ui"]) ? b["ui"] : Jsn.Null
        v["ui_error"] := b["ui_error"] != "" ? b["ui_error"] : Jsn.Null
        v["has_settings"] := Jsn.Bool(IsObject(b["settings"]))
        v["config_missing"] := IsObject(b["settings"]) ? ctx.botConfig.Missing(b["id"], b["settings"]) : []
        v["panel_open"] := Jsn.Bool(ctx.panels.Has(b["id"]))
    }

    static Views(ctx, list) {
        running := ctx.runner.Running()
        week := BotRoutes.WeekStats(ctx.store.Stats(), Tempo.Epoch())
        out := []
        for b in list
            out.Push(BotRoutes.View(ctx, b, running, week))
        return out
    }

    static List(ctx, req) => Router.Res(200, BotRoutes.Views(ctx, ctx.catalog.List()))

    static Refresh(ctx, req) {
        list := ctx.catalog.Refresh()
        ctx.pub.Publish("system", Map("reason", "bots"))
        return Router.Res(200, BotRoutes.Views(ctx, list))
    }

    ; Traduz erros do runner para status sem expor detalhes internos.
    static RunnerError(e) {
        if !(e is RunnerError)
            throw e
        switch e.kind {
            case "unknown":
                return Router.Err(404, "Bot não encontrado.")
            case "already":
                return Router.Err(409, "O bot já está em execução.")
            case "not_running":
                return Router.Err(409, "O bot não está em execução.")
            case "no_stdin":
                return Router.Err(409, "Este bot não aceita comandos.")
            case "too_large":
                return Router.Err(413, "Comando grande demais.")
            case "queue_full":
                return Router.Err(503, "A fila de comandos do bot está cheia; tente de novo.")
            case "shutting":
                return Router.Err(503, "O orquestrador está encerrando.")
            case "timeout":
                return Router.Err(504, "O bot não fechou a tempo.")
            case "config_missing":
                return Router.Err(422, "Preencha as configurações obrigatórias.")
            case "infra":
                return Router.Err(422, e.Message)
        }
        throw e
    }

    static Start(ctx, req) {
        refused := ConfigRoutes.MissingResponse(ctx, ctx.catalog.Lookup(req.params[1]))
        if IsObject(refused)
            return refused
        try {
            return Router.Res(200, Map("execution", ctx.runner.Start(req.params[1], { trigger: "manual" })))
        } catch as e {
            return BotRoutes.RunnerError(e)
        }
    }

    static Stop(ctx, req) {
        try {
            ctx.runner.Stop(req.params[1])
            return Router.Ok()
        } catch as e {
            return BotRoutes.RunnerError(e)
        }
    }

    ; Assincrono: para o bot, espera ele fechar e inicia de novo; responde so no fim.
    static Restart(ctx, req) {
        id := req.params[1]
        if !IsObject(ctx.catalog.Lookup(id))
            return Router.Err(404, "Bot não encontrado.")
        refused := ConfigRoutes.MissingResponse(ctx, ctx.catalog.Lookup(id))
        if IsObject(refused)
            return refused
        respond := req.respond
        ctx.runner.Restart(id, (exec, err) => BotRoutes.RestartDone(respond, exec, err))
        return ""
    }

    static RestartDone(respond, exec, err) {
        if IsObject(err) {
            try {
                respond(BotRoutes.RunnerError(err))
            } catch {
                respond(Router.Err(500, "Não foi possível executar a ação; veja os logs do bot."))
            }
            return
        }
        respond(Router.Res(200, Map("execution", exec)))
    }

    ; Valida {minutes_saved?, minutes_per_item?, timeout_seconds?}. Devolve "" ou a resposta de erro.
    static CheckSettings(body) {
        bad := Router.CheckBody(body, ["minutes_saved", "minutes_per_item", "timeout_seconds"])
        if IsObject(bad)
            return bad
        for k, v in body {
            if (v = "")
                continue  ; null = campo ausente
            if !Router.IsNum(v)
                return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
            limitOk := k = "timeout_seconds" ? (v >= 0 && v <= BotRoutes.MaxTimeoutSec && v = Integer(v)) : (v >= 0 && v <= BotRoutes.MaxMinutes)
            if !limitOk
                return Router.Err(400, "Valores fora do permitido (minutos ≥ 0; tempo limite de 0 a 7 dias, 0 = sem limite).")
        }
        return ""
    }

    static Settings(ctx, req) {
        id := req.params[1]
        if !IsObject(ctx.catalog.Lookup(id))
            return Router.Err(404, "Bot não encontrado.")
        bad := BotRoutes.CheckSettings(req.body)
        if IsObject(bad)
            return bad
        merged := ctx.catalog.SettingsFor(id)
        for k, v in req.body {
            if (v != "")
                merged[k] := k = "timeout_seconds" ? Integer(v) : v
        }
        try {
            ctx.catalog.SaveSettings(id, merged)
        } catch as e {
            ctx.Log("salvando ajustes do bot " id ": " e.Message)
            return Router.Err(500, "Não foi possível salvar os ajustes.")
        }
        ctx.pub.Publish("system", Map("reason", "settings"))
        b := ctx.catalog.Lookup(id)
        return Router.Res(200, BotRoutes.View(ctx, b, ctx.runner.Running(), BotRoutes.WeekStats(ctx.store.Stats(), Tempo.Epoch())))
    }
}
