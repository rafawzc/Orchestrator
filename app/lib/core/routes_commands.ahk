#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\command_check.ahk"
; POST /api/bots/{id}/commands (BOT-PANEL.md, 5.1). Assincrona: responde quando chega o ORCH_ACK.
; args e data do ACK sao dado real (classe B): nada daqui vai para log, so o nome da acao.

class CommandRoutes {
    static AckTimeoutMs := 10000
    ; Limite do corpo em CARACTERES (rota); o limite da linha no stdin e em BYTES (RunnerSend.MaxLineBytes).
    static MaxCommandChars := 61440

    static Post(ctx, req) {
        botId := req.params[1]
        bot := ctx.catalog.Lookup(botId)
        if (!IsObject(bot) || !IsObject(bot["ui"]))
            return Router.Err(404, "Bot não encontrado.")
        bad := Router.CheckBody(req.body, ["name", "args"])
        if IsObject(bad)
            return bad
        if (StrLen(Jsn.Dump(req.body)) > CommandRoutes.MaxCommandChars)
            return Router.Err(413, "Comando grande demais.")
        action := CommandCheck.Find(bot["ui"], req.body.Get("name", ""))
        if !IsObject(action)
            return Router.Err(404, "Ação não encontrada.")
        bad := CommandRoutes.CheckState(ctx, botId, action)
        if IsObject(bad)
            return bad
        inbox := ""
        try inbox := Handoff.For(ctx.cfg.HandoffDir, botId)["inbox"]
        res := CommandCheck.Args(action, req.body.Get("args", ""), inbox)
        if (res["details"].Length > 0)
            return Router.Res(422, Map("error", "Dados da ação inválidos.", "details", res["details"]))
        return CommandRoutes.Dispatch(ctx, req, botId, action["id"], res["args"])
    }

    ; 409 se o bot nao esta rodando (o `when` e conferido contra o ultimo status: best-effort, o ACK do bot decide), a sessao ainda esta iniciando ou a acao nao vale no estado atual.
    static CheckState(ctx, botId, action) {
        if (!ctx.runner.runs.Has(botId) || !ctx.panels.Has(botId) || ctx.panels.Session(botId) = "ended")
            return Router.Err(409, "O bot não está em execução.")
        state := ctx.panels.State(botId)
        if (ctx.panels.Session(botId) = "starting" || !Router.Has(action["when"], state))
            return Router.Err(409, "Essa ação não está disponível agora.")
        return ""
    }

    ; Previa nao tem efeito colateral: pode ir junto com outra acao pendente.
    static Exempt(name) => RegExMatch(name, "\.preview$")

    ; Uma acao do operador por vez por bot: a segunda espera o ACK (ou o tempo esgotar) da primeira.
    static Dispatch(ctx, req, botId, name, args) {
        exempt := CommandRoutes.Exempt(name)
        if (!exempt && ctx.cmdPending.Has(botId) && ctx.cmdPending[botId].execId = ctx.runner.ExecId(botId))
            return Router.Err(409, "Comando anterior ainda pendente.")
        try {
            id := ctx.runner.Send(botId, "action", name, args)
        } catch as e {
            return BotRoutes.RunnerError(e)
        }
        ctx.panels.Touch(botId)
        execId := ctx.runner.ExecId(botId)
        state := { done: false }
        respond := req.respond
        cb := (ack) => CommandRoutes.Answer(ctx, state, respond, ack, botId, exempt)
        if !ctx.panels.ExpectAck(botId, id, cb) {
            ctx.runner.CancelQueued(botId, id, execId)
            return Router.Err(409, "O bot não está em execução.")
        }
        if !exempt
            ctx.cmdPending[botId] := { execId: execId, id: id }
        SetTimer(() => CommandRoutes.TimedOut(ctx, state, respond, botId, id, execId, exempt), -CommandRoutes.AckTimeoutMs)
        return ""
    }

    static Release(ctx, botId, exempt) {
        if !exempt
            ctx.cmdPending.Delete(botId)
    }

    static Answer(ctx, state, respond, ack, botId, exempt) {
        if state.done
            return
        state.done := true
        CommandRoutes.Release(ctx, botId, exempt)
        if ack["ok"] {
            body := Map("ok", JSON.true)
            if (ack["data"] != "")
                body["data"] := ack["data"]
            respond(Router.Res(200, body))
        } else if ack.Has("ended") {
            respond(Router.Err(409, "O bot não está em execução."))
        } else {
            respond(Router.Err(422, ack["error"] != "" ? ack["error"] : "O bot recusou o comando."))
        }
    }

    ; 504: se nenhum byte saiu, o comando e tirado da fila (nao roda depois); se ja saiu, o resultado e
    ; desconhecido (o bot pode ter executado). Os ids de comando recomecam a cada execucao: confere execId.
    static TimedOut(ctx, state, respond, botId, id, execId, exempt) {
        if state.done
            return
        state.done := true
        CommandRoutes.Release(ctx, botId, exempt)
        ctx.panels.CancelAck(botId, id, execId)
        removed := ctx.runner.CancelQueued(botId, id, execId)
        respond(Router.Err(504, removed ? "O bot não respondeu a tempo; o comando foi cancelado."
            : "O bot não respondeu a tempo; o comando pode ter sido executado."))
    }
}
