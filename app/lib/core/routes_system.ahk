#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\overview.ahk"
; Rotas /api/overview, /api/system, /api/system/settings, /api/shutdown, /api/window/hide e /api/clipboard.

class SystemRoutes {
    static MaxHourlyCost := 1000000
    static MaxClipboardBytes := 1048576

    static Overview(ctx, req) {
        days := 7
        if (req.query.Has("days") && req.query["days"] != "") {
            q := req.query["days"]
            if (!RegExMatch(q, "^\d{1,3}$") || Integer(q) < 1 || Integer(q) > 7)
                return Router.Err(400, "Parâmetro days deve ser de 1 a 7.")
            days := Integer(q)
        }
        ov := Overview.Build(ctx.store.Stats(), ctx.catalog.List(), days, ctx.cfg.HourlyCost, Tempo.Epoch())
        return Router.Res(200, ov)
    }

    ; true quando o AutoHotkey usado pelos bots e uma instalacao (nao o portatil de tools\ahk).
    static AhkInstalled(ctx, ahk) {
        if (ahk = "")
            return false
        return !InStr(ahk, ctx.cfg.ToolsDir "\ahk\")
    }

    static SystemInfo(ctx) {
        cfg := ctx.cfg
        ahk := ctx.runner.AhkPath()
        SplitPath(ahk, &ahkName)
        warning := cfg.Warning
        if (ctx.catalog.Warning != "")
            warning := warning != "" ? warning " " ctx.catalog.Warning : ctx.catalog.Warning
        now := Tempo.Epoch()
        return Map("version", ctx.version != "" ? ctx.version : "dev", "started_at", Tempo.Iso(ctx.startedAt), "uptime_seconds", now - ctx.startedAt,
            "ahk_found", Jsn.Bool(ahk != ""), "ahk_name", ahkName, "ahk_version", A_AhkVersion,
            "ahk_installed", Jsn.Bool(SystemRoutes.AhkInstalled(ctx, ahk)), "webview2_version", ctx.webview2Version,
            "bots", ctx.catalog.List().Length, "running", ctx.runner.runs.Count,
            "detail_retention_hours", cfg.DetailRetentionHours, "stats_days", cfg.AggregateRetentionDays,
            "hourly_cost", cfg.HourlyCost, "memory_mb", Util.MemoryMB(), "inbox_retention_days", cfg.InboxRetentionDays,
            "persist_error", ctx.store.PersistError(), "config_warning", warning)
    }

    static Info(ctx, req) => Router.Res(200, SystemRoutes.SystemInfo(ctx))

    static Settings(ctx, req) {
        bad := Router.CheckBody(req.body, ["hourly_cost"])
        if IsObject(bad)
            return bad
        v := req.body.Has("hourly_cost") ? req.body["hourly_cost"] : ""
        if (!Router.IsNum(v) || v < 0 || v > SystemRoutes.MaxHourlyCost)
            return Router.Err(400, "hourly_cost deve ser um número entre 0 e 1.000.000.")
        previous := ctx.cfg.HourlyCost
        ctx.cfg.HourlyCost := v
        try {
            ctx.cfg.Save()
        } catch as e {
            ctx.cfg.HourlyCost := previous
            ctx.Log("salvando configuração: " e.Message)
            return Router.Err(500, "Não foi possível salvar a configuração.")
        }
        ctx.pub.Publish("system", Map("reason", "settings"))
        return Router.Res(200, SystemRoutes.SystemInfo(ctx))
    }

    ; Responde 202 antes de parar os bots e sair (a saida roda num timer curto).
    static Shutdown(ctx, req) {
        if ctx.shutdownFn
            SetTimer(ctx.shutdownFn, -250)
        return Router.Res(202, Map("ok", JSON.true))
    }

    static Hide(ctx, req) {
        if ctx.hideFn
            SetTimer(ctx.hideFn, -50)
        return Router.Ok()
    }

    ; POST /api/clipboard {text}: copia para a area de transferencia do Windows (docs\BOT-PANEL.md, 5.5).
    ; O texto e dado real do painel: nunca vai para log nem para mensagem de erro.
    static Clipboard(ctx, req) {
        body := req.body
        if (Type(body) != "Map" || body.Count != 1 || !body.Has("text") || Type(body["text"]) != "String")
            return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        text := body["text"]
        if (StrPut(text, "UTF-8") - 1 > SystemRoutes.MaxClipboardBytes)
            return Router.Err(413, "Texto grande demais para a área de transferência.")
        try {
            A_Clipboard := text
            if (text != "" && (!ClipWait(1) || A_Clipboard != text))
                throw Error("área de transferência não aceitou")
        } catch {
            return Router.Err(500, "Não foi possível copiar para a área de transferência.")
        }
        return Router.Ok()
    }

    static GetTheme(ctx, req) => Router.Res(200, Map("theme", ctx.uiTheme))

    ; Body: {theme: "light"|"dark"|"system", effective: "light"|"dark"}. Salva a preferência
    ; (o perfil do WebView2 é apagado a cada abertura) e pinta a barra de título do Windows.
    static SetTheme(ctx, req) {
        bad := Router.CheckBody(req.body, ["theme", "effective"])
        if IsObject(bad)
            return bad
        theme := req.body.Has("theme") ? req.body["theme"] : ""
        effective := req.body.Has("effective") ? req.body["effective"] : ""
        if (!UiPrefs.ValidTheme(theme) || !(effective == "light" || effective == "dark"))
            return Router.Err(422, "Tema inválido.")
        if (theme != ctx.uiTheme) {
            try UiPrefs.SaveTheme(ctx.cfg.DataDir, theme)
            catch as e
                ctx.Log("tema: falha ao salvar a preferência: " e.Message)
            ctx.uiTheme := theme
        }
        if ctx.themeFn
            (ctx.themeFn)(effective == "dark")
        return Router.Res(200, Map("theme", theme))
    }
}
