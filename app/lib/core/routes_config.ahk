#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\bot_config.ahk"
; GET e PUT /api/bots/{id}/config (docs\BOT-PANEL.md, 5.4).
; Valores sao configuracao do operador e segredos sao classe C: nada daqui vai para log (so o id do bot) e
; nenhuma mensagem de erro repete valores. A UI nunca recebe o texto de um segredo.
;
; PUT com o bot rodando manda cmd "config" com os valores completos e so grava depois do ACK. Bot rodando
; sem painel (so settings) nao tem como confirmar: o comando e enviado e a gravacao segue.

class ConfigRoutes {
    static AckTimeoutMs := 10000
    static Pending := Map()   ; bot_id -> true enquanto espera o ACK de um PUT

    static Find(ctx, botId) {
        bot := ctx.catalog.Lookup(botId)
        return IsObject(bot) && IsObject(bot["settings"]) ? bot : ""
    }

    static Body(ctx, bot) {
        body := ctx.botConfig.Public(bot["id"], bot["settings"])
        body["schema"] := bot["settings"]
        return body
    }

    static Get(ctx, req) {
        bot := ConfigRoutes.Find(ctx, req.params[1])
        if !IsObject(bot)
            return Router.Err(404, "Bot não encontrado.")
        return Router.Res(200, ConfigRoutes.Body(ctx, bot))
    }

    static Put(ctx, req) {
        bot := ConfigRoutes.Find(ctx, req.params[1])
        if !IsObject(bot)
            return Router.Err(404, "Bot não encontrado.")
        bad := Router.CheckBody(req.body, ["values"])
        if IsObject(bad)
            return bad
        values := req.body.Get("values", "")
        if (Type(values) != "Map" || BotConfig.Unknown(bot["settings"], values) != "")
            return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        if ConfigRoutes.Pending.Has(bot["id"])
            return Router.Err(409, "Já existe uma gravação de configuração em andamento.")
        try {
            return ConfigRoutes.Plan(ctx, req, bot, values)
        } catch as e {
            if (e is RunnerError)
                return BotRoutes.RunnerError(e)
            ConfigRoutes.Failed(ctx, bot, e)
            return Router.Err(500, "Não foi possível gravar a configuração.")
        }
    }

    ; So o tipo do erro e o id do bot vao para o log (a mensagem do AHK pode citar o valor).
    static Failed(ctx, bot, e) {
        ctx.Log("config do bot " bot["id"] ": falha (" Type(e) ", " e.What ")")
    }

    static Plan(ctx, req, bot, values) {
        id := bot["id"]
        plan := BotConfig.Plan(bot["settings"], ctx.botConfig.Load(id)["values"], values)
        if (plan["details"].Length > 0)
            return Router.Res(422, Map("error", "Configurações inválidas.", "details", plan["details"]))
        active := ctx.runner.runs.Has(id) ? ctx.runner.runs[id] : ""
        if (!IsObject(active) || active.finished || !active.hasStdin)
            return ConfigRoutes.Commit(ctx, bot, plan)
        proposed := ctx.botConfig.Proposed(id, bot["settings"], plan)
        try {
            cmdId := ctx.runner.Send(id, "config", "", Map("values", proposed))
        } catch as e {
            if (e is RunnerError && (e.kind = "not_running" || e.kind = "no_stdin"))
                return ConfigRoutes.Commit(ctx, bot, plan)
            throw e
        }
        if !ctx.panels.Has(id)
            return ConfigRoutes.Commit(ctx, bot, plan)
        return ConfigRoutes.Await(ctx, req, bot, plan, cmdId, ConfigRoutes.SecretTexts(bot["settings"], proposed))
    }

    static SecretTexts(schema, proposed) {
        texts := []
        for f in schema["fields"] {
            if (f["type"] = "secret" && proposed[f["id"]] != "")
                texts.Push(proposed[f["id"]])
        }
        return texts
    }

    static Await(ctx, req, bot, plan, cmdId, texts) {
        id := bot["id"]
        state := { done: false }
        respond := req.respond
        cb := (ack) => ConfigRoutes.Acked(ctx, state, respond, bot, plan, texts, ack)
        if !ctx.panels.ExpectAck(id, cmdId, cb)
            return ConfigRoutes.Commit(ctx, bot, plan)
        ConfigRoutes.Pending[id] := true
        SetTimer(() => ConfigRoutes.TimedOut(ctx, state, respond, id, cmdId), -ConfigRoutes.AckTimeoutMs)
        return ""
    }

    static Acked(ctx, state, respond, bot, plan, texts, ack) {
        if state.done
            return
        state.done := true
        ConfigRoutes.Pending.Delete(bot["id"])
        if (ack["ok"] || ack.Has("ended")) {
            respond(ConfigRoutes.Commit(ctx, bot, plan))
            return
        }
        err := ack["error"] != "" ? ack["error"] : "O bot recusou a configuração."
        for t in texts {
            if InStr(err, t)
                err := "O bot recusou a configuração."
        }
        respond(Router.Err(422, err))
    }

    static TimedOut(ctx, state, respond, botId, cmdId) {
        if state.done
            return
        state.done := true
        ConfigRoutes.Pending.Delete(botId)
        ctx.panels.CancelAck(botId, cmdId)
        respond(Router.Err(504, "O bot não respondeu a tempo; nada foi gravado."))
    }

    static Commit(ctx, bot, plan) {
        try {
            ctx.botConfig.Apply(bot["id"], bot["settings"], plan)
        } catch as e {
            ConfigRoutes.Failed(ctx, bot, e)
            return Router.Err(500, "Não foi possível gravar a configuração; nada foi alterado.")
        }
        ctx.pub.Publish("system", Map("reason", "settings"))
        return Router.Res(200, ConfigRoutes.Body(ctx, bot))
    }

    ; Obrigatorios sem valor: 422 para start/restart (ids e rotulos, nunca valores). "" se esta tudo preenchido.
    static MissingResponse(ctx, bot) {
        if !IsObject(bot) || !IsObject(bot["settings"])
            return ""
        missing := ctx.botConfig.Missing(bot["id"], bot["settings"])
        if (missing.Length = 0)
            return ""
        labels := Map()
        for f in bot["settings"]["fields"]
            labels[f["id"]] := f["label"]
        details := []
        for id in missing
            details.Push(Map("field", id, "label", labels[id], "message", "Campo obrigatório: " labels[id] "."))
        return Router.Res(422, Map("error", "Preencha as configurações obrigatórias.", "details", details))
    }
}
