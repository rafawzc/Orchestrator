#Requires AutoHotkey v2.0
; Rotas do painel do bot: /api/bots/{id}/panel e /api/bots/{id}/prompts/{pid} (BOT-PANEL.md, 5.2 e 5.3).
; O corpo das respostas e dado real do painel (classe B): nada daqui vai para log.

class PanelRoutes {
    static Snapshot(ctx, req) {
        snap := ctx.panels.Snapshot(req.params[1])
        return IsObject(snap) ? Router.Res(200, snap) : Router.Err(404, "Painel não encontrado.")
    }

    ; A UI encerra a sessao antes (POST /stop) e so entao apaga o painel.
    static Close(ctx, req) {
        switch ctx.panels.Delete(req.params[1]) {
            case "ok":
                return Router.Ok()
            case "running":
                return Router.Err(409, "A sessão ainda está em execução; encerre antes de fechar o painel.")
        }
        return Router.Err(404, "Painel não encontrado.")
    }

    ; Resposta do operador a um ORCH_PROMPT: vira o comando prompt_reply no stdin do bot.
    static Reply(ctx, req) {
        botId := req.params[1]
        promptId := req.params[2]
        bad := Router.CheckBody(req.body, ["answer"])
        if IsObject(bad)
            return bad
        if !RegExMatch(promptId, PanelExtras.PromptIdRe)
            return Router.Err(400, "Id de pergunta inválido.")
        if !PanelRoutes.AsBool(req.body.Get("answer", ""), &answer)
            return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        if !ctx.panels.Has(botId)
            return Router.Err(404, "Painel não encontrado.")
        if (ctx.panels.Session(botId) = "ended")
            return Router.Err(409, "O bot não está em execução.")
        if !ctx.panels.HasPrompt(botId, promptId)
            return Router.Err(404, "Pergunta não encontrada ou já respondida.")
        if !ctx.panels.Send(botId, "prompt_reply", Map("prompt_id", promptId, "answer", Jsn.Bool(answer)))
            return Router.Err(503, "Não foi possível enviar a resposta ao bot agora; tente de novo.")
        ctx.panels.TakePrompt(botId, promptId)
        ctx.panels.Touch(botId)
        return Router.Ok()
    }

    ; Booleano do corpo: 0/1 (JSON lido pelo host) ou JSON.true/false.
    static AsBool(v, &out) {
        out := false
        if (Type(v) = "Integer" && (v = 0 || v = 1)) {
            out := v = 1
            return true
        }
        if (Type(v) != "ComValue")
            return false
        out := v == JSON.true
        return out || v == JSON.false
    }
}
