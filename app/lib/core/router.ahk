#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\context.ahk"
#Include "%A_LineFile%\..\routes_bots.ahk"
#Include "%A_LineFile%\..\routes_data.ahk"
#Include "%A_LineFile%\..\routes_system.ahk"
#Include "%A_LineFile%\..\routes_panel.ahk"
#Include "%A_LineFile%\..\routes_commands.ahk"
#Include "%A_LineFile%\..\routes_config.ahk"
; Recebe {method, path, query, body} e devolve {status, body} (contrato em docs\BRIDGE.md
; e API-referencia-go.md). Sem rede: nao ha token, cookie, Host nem Origin.

class Router {
    static MaxJsonBody := 1048576

    ; Tabela: [metodo, regex do caminho, funcao(ctx, req)]. Os grupos da regex viram req.params.
    static Table := ""

    __New(ctx) {
        this.ctx := ctx
        if !IsObject(Router.Table)
            Router.Table := Router.BuildTable()
    }

    static BuildTable() {
        id := "([^/]+)"
        return [
            ["GET", "^/api/overview$", (c, r) => SystemRoutes.Overview(c, r)],
            ["GET", "^/api/system$", (c, r) => SystemRoutes.Info(c, r)],
            ["PUT", "^/api/system/settings$", (c, r) => SystemRoutes.Settings(c, r)],
            ["POST", "^/api/shutdown$", (c, r) => SystemRoutes.Shutdown(c, r)],
            ["POST", "^/api/window/hide$", (c, r) => SystemRoutes.Hide(c, r)],
            ["POST", "^/api/clipboard$", (c, r) => SystemRoutes.Clipboard(c, r)],
            ["GET", "^/api/window/theme$", (c, r) => SystemRoutes.GetTheme(c, r)],
            ["PUT", "^/api/window/theme$", (c, r) => SystemRoutes.SetTheme(c, r)],
            ["GET", "^/api/bots$", (c, r) => BotRoutes.List(c, r)],
            ["POST", "^/api/bots/refresh$", (c, r) => BotRoutes.Refresh(c, r)],
            ["POST", "^/api/bots/" id "/start$", (c, r) => BotRoutes.Start(c, r)],
            ["POST", "^/api/bots/" id "/stop$", (c, r) => BotRoutes.Stop(c, r)],
            ["POST", "^/api/bots/" id "/restart$", (c, r) => BotRoutes.Restart(c, r)],
            ["PUT", "^/api/bots/" id "/settings$", (c, r) => BotRoutes.Settings(c, r)],
            ["GET", "^/api/bots/" id "/panel$", (c, r) => PanelRoutes.Snapshot(c, r)],
            ["DELETE", "^/api/bots/" id "/panel$", (c, r) => PanelRoutes.Close(c, r)],
            ["GET", "^/api/bots/" id "/config$", (c, r) => ConfigRoutes.Get(c, r)],
            ["PUT", "^/api/bots/" id "/config$", (c, r) => ConfigRoutes.Put(c, r)],
            ["POST", "^/api/bots/" id "/commands$", (c, r) => CommandRoutes.Post(c, r)],
            ["POST", "^/api/bots/" id "/prompts/" id "$", (c, r) => PanelRoutes.Reply(c, r)],
            ["GET", "^/api/executions$", (c, r) => DataRoutes.Executions(c, r)],
            ["GET", "^/api/logs$", (c, r) => DataRoutes.Logs(c, r)],
            ["GET", "^/api/alerts$", (c, r) => DataRoutes.Alerts(c, r)],
            ["POST", "^/api/alerts/ack-all$", (c, r) => DataRoutes.AckAll(c, r)],
            ["POST", "^/api/alerts/" id "/ack$", (c, r) => DataRoutes.AckAlert(c, r)],
            ["GET", "^/api/chains$", (c, r) => DataRoutes.ListChains(c, r)],
            ["POST", "^/api/chains$", (c, r) => DataRoutes.CreateChain(c, r)],
            ["PUT", "^/api/chains/" id "$", (c, r) => DataRoutes.UpdateChain(c, r)],
            ["DELETE", "^/api/chains/" id "$", (c, r) => DataRoutes.DeleteChain(c, r)],
            ["POST", "^/api/chains/" id "/run$", (c, r) => DataRoutes.RunChain(c, r)],
            ["GET", "^/api/chain-runs$", (c, r) => DataRoutes.ChainRuns(c, r)],
            ["GET", "^/api/handoff/" id "$", (c, r) => DataRoutes.HandoffList(c, r)],
            ["POST", "^/api/handoff/" id "/upload$", (c, r) => DataRoutes.HandoffUpload(c, r)],
            ["POST", "^/api/handoff/" id "/move$", (c, r) => DataRoutes.HandoffMove(c, r)]
        ]
    }

    ; ---------------------------------------------------------------- respostas

    static Res(status, body) => Map("status", status, "body", body)
    static Err(status, msg) => Router.Res(status, Map("error", msg))
    static Ok() => Router.Res(200, Map("ok", JSON.true))

    ; ---------------------------------------------------------------- entrada

    ; Despacha uma requisicao; respond(res) e chamado exatamente uma vez (na hora, ou depois
    ; para rotas assincronas como restart).
    Handle(req, respond) {
        try {
            res := this.Dispatch(req, respond)
        } catch as e {
            ; Rotas de configuracao: a mensagem do AHK pode citar o valor enviado, entao so o tipo vai para o log.
            what := Router.LogPath(req.Get("path", "")) = "/api/bots/{id}/config" ? Type(e) : e.Message
            this.ctx.Log("rota " req.Get("method", "") " " Router.LogPath(req.Get("path", "")) ": " what " (" e.What ")")
            res := Router.Err(500, "Não foi possível executar a ação; veja os logs do bot.")
        }
        if IsObject(res)
            respond(res)
    }

    ; Caminho para o log: rotas do painel mostram so o modelo (os ids vem do bot e podem ter dado).
    static LogPath(path) {
        if RegExMatch(path, "^/api/bots/[^/]+/panel$")
            return "/api/bots/{id}/panel"
        if RegExMatch(path, "^/api/bots/[^/]+/config$")
            return "/api/bots/{id}/config"
        if RegExMatch(path, "^/api/bots/[^/]+/prompts/")
            return "/api/bots/{id}/prompts/{pid}"
        return path
    }

    ; Versao sincrona (testes): espera a resposta chegar.
    HandleSync(req, timeoutMs := 15000) {
        box := { res: "" }
        this.Handle(req, (r) => box.res := r)
        WaitFor(() => IsObject(box.res), timeoutMs)
        return box.res
    }

    Dispatch(req, respond) {
        method := StrUpper(req.Get("method", "GET"))
        path := req.Get("path", "")
        r := {
            method: method, path: path, params: [], respond: respond,
            query: Router.AsMap(req.Get("query", "")), body: req.Has("body") ? req["body"] : ""
        }
        if (SubStr(path, 1, 5) != "/api/")
            return Router.Err(404, "Rota não encontrada.")
        for row in Router.Table {
            if (row[1] != method || !RegExMatch(path, row[2], &m))
                continue
            loop m.Count
                r.params.Push(Router.UriDecode(m[A_Index]))
            return row[3](this.ctx, r)
        }
        return Router.Err(404, "Rota não encontrada.")
    }

    static AsMap(v) {
        if (Type(v) != "Map")
            return Map()
        out := Map()
        for k, x in v
            out[k] := Type(x) = "String" ? x : String(x)
        return out
    }

    static UriDecode(s) {
        if !InStr(s, "%")
            return s
        bytes := Buffer(StrLen(s) * 3)
        n := 0
        i := 1
        len := StrLen(s)
        while (i <= len) {
            ch := SubStr(s, i, 1)
            if (ch = "%" && i + 2 <= len && RegExMatch(SubStr(s, i + 1, 2), "^[0-9A-Fa-f]{2}$")) {
                NumPut("UChar", Integer("0x" SubStr(s, i + 1, 2)), bytes, n)
                n += 1
                i += 3
                continue
            }
            n += StrPut(ch, bytes.Ptr + n, StrPut(ch, "UTF-8") - 1, "UTF-8")
            i += 1
        }
        return StrGet(bytes, n, "UTF-8")
    }

    ; ---------------------------------------------------------------- validacao

    ; Inteiro nao negativo opcional da query: devolve true e preenche &val (0 se ausente).
    static IntParam(query, name, &val) {
        val := 0
        if !query.Has(name) || query[name] = ""
            return true
        if !RegExMatch(query[name], "^\d{1,15}$")
            return false
        val := Integer(query[name])
        return true
    }

    ; O corpo precisa ser um objeto JSON so com os campos permitidos (campos desconhecidos
    ; ou outro tipo viram erro). Devolve "" se estiver ok, senao a resposta de erro.
    static CheckBody(body, allowed) {
        if (Type(body) != "Map")
            return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        if (StrLen(Jsn.Dump(body)) > Router.MaxJsonBody)
            return Router.Err(413, "Corpo da requisição grande demais.")
        for k, v in body {
            if !Router.Has(allowed, k)
                return Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        }
        return ""
    }

    static Has(list, item) {
        for x in list {
            if (x = item)
                return true
        }
        return false
    }

    static IsNum(v) => Type(v) = "Integer" || Type(v) = "Float"
}
