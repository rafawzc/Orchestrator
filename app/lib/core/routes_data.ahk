#Requires AutoHotkey v2.0
; Rotas de dados: execucoes, logs, alertas, cadeias, execucoes de cadeia e troca de arquivos.

class DataRoutes {
    static MaxUploadBytes := 10 * 1024 * 1024
    static MaxListedFiles := 50

    static Executions(ctx, req) {
        if !Router.IntParam(req.query, "limit", &limit)
            return Router.Err(400, "Parâmetro limit inválido.")
        return Router.Res(200, ctx.store.Executions(req.query.Get("bot", ""), limit))
    }

    static Logs(ctx, req) {
        q := req.query
        if (!Router.IntParam(q, "limit", &limit) || !Router.IntParam(q, "execution", &execId) || !Router.IntParam(q, "since", &since))
            return Router.Err(400, "Parâmetro numérico inválido.")
        return Router.Res(200, ctx.store.Logs(Map("bot", q.Get("bot", ""), "execution", execId, "level", q.Get("level", ""),
            "q", q.Get("q", ""), "since", since, "limit", limit)))
    }

    static Alerts(ctx, req) => Router.Res(200, ctx.store.Alerts())

    static AckAll(ctx, req) {
        ctx.store.AckAlert(0)
        return Router.Ok()
    }

    static AckAlert(ctx, req) {
        id := req.params[1]
        if (!RegExMatch(id, "^\d{1,15}$") || Integer(id) <= 0)
            return Router.Err(400, "Id de alerta inválido.")
        ctx.store.AckAlert(Integer(id))
        return Router.Ok()
    }

    ; ---------------------------------------------------------------- cadeias

    static ChainError(ctx, e, fallback) {
        if !(e is ChainError)
            throw e
        switch e.kind {
            case "invalid":
                return Router.Err(400, e.Message)
            case "not_found":
                return Router.Err(404, "Cadeia não encontrada.")
            case "duplicate":
                return Router.Err(409, "Já existe uma cadeia com esse nome.")
            case "already":
                return Router.Err(409, "Esta cadeia já está rodando.")
            case "panel":
                return Router.Err(422, e.Message)
            case "closed":
                return Router.Err(503, "O orquestrador está encerrando.")
        }
        ctx.Log("cadeias: " e.Message)
        return Router.Err(500, fallback)
    }

    static ListChains(ctx, req) => Router.Res(200, ctx.chains.List())

    ; Corpo da cadeia: name (texto), steps (lista de textos), stop_on_error (booleano), id (ignorado).
    static ChainBody(body) {
        bad := Router.CheckBody(body, ["id", "name", "steps", "stop_on_error"])
        if IsObject(bad)
            return bad
        invalid := Router.Err(400, "JSON inválido ou com campos desconhecidos.")
        if (body.Has("name") && Type(body["name"]) != "String")
            return invalid
        if (body.Has("steps") && Type(body["steps"]) != "Array")
            return invalid
        if body.Has("steps") {
            for s in body["steps"] {
                if (Type(s) != "String")
                    return invalid
            }
        }
        return ""
    }

    static SaveChain(ctx, body, id) {
        bad := DataRoutes.ChainBody(body)
        if IsObject(bad)
            return bad
        c := Map("id", id, "name", body.Get("name", ""), "steps", body.Has("steps") ? body["steps"] : [],
            "stop_on_error", body.Get("stop_on_error", 0) ? 1 : 0)
        try {
            return Router.Res(200, ctx.chains.Save(c))
        } catch as e {
            return DataRoutes.ChainError(ctx, e, "Não foi possível salvar a cadeia.")
        }
    }

    static CreateChain(ctx, req) => DataRoutes.SaveChain(ctx, req.body, "")

    static UpdateChain(ctx, req) {
        id := req.params[1]
        if !IsObject(ctx.chains.Get(id))
            return Router.Err(404, "Cadeia não encontrada.")
        return DataRoutes.SaveChain(ctx, req.body, id)
    }

    static DeleteChain(ctx, req) {
        try {
            ctx.chains.Delete(req.params[1])
            return Router.Ok()
        } catch as e {
            return DataRoutes.ChainError(ctx, e, "Não foi possível apagar a cadeia.")
        }
    }

    static RunChain(ctx, req) {
        try {
            return Router.Res(200, ctx.chains.Run(req.params[1]))
        } catch as e {
            return DataRoutes.ChainError(ctx, e, "Não foi possível iniciar a cadeia.")
        }
    }

    static ChainRuns(ctx, req) {
        if !Router.IntParam(req.query, "limit", &limit)
            return Router.Err(400, "Parâmetro limit inválido.")
        if (limit = 0 || limit > 200)
            limit := 50
        return Router.Res(200, ctx.store.ChainRuns(req.query.Get("chain", ""), limit))
    }

    ; ---------------------------------------------------------------- troca de arquivos

    ; Valida o bot e devolve (criando) as pastas dele, ou a resposta de erro.
    static Dirs(ctx, req) {
        id := req.params[1]
        if !IsObject(ctx.catalog.Lookup(id))
            return Router.Err(404, "Bot não encontrado.")
        try {
            return Handoff.For(ctx.cfg.HandoffDir, id)
        } catch as e {
            ctx.Log("pastas de troca do bot " id ": " e.Message)
            return Router.Err(500, "Não foi possível acessar as pastas de troca.")
        }
    }

    static HandoffList(ctx, req) {
        dirs := DataRoutes.Dirs(ctx, req)
        if (Type(dirs) != "Map" || !dirs.Has("inbox"))
            return dirs
        return Router.Res(200, Handoff.Summarize(dirs, DataRoutes.MaxListedFiles))
    }

    static Base64Decode(text, &size) {
        size := 0
        if !DllCall("crypt32\CryptStringToBinaryW", "str", text, "uint", 0, "uint", 1, "ptr", 0, "uint*", &size, "ptr", 0, "ptr", 0)
            return ""
        buf := Buffer(Max(size, 1))
        if !DllCall("crypt32\CryptStringToBinaryW", "str", text, "uint", 0, "uint", 1, "ptr", buf, "uint*", &size, "ptr", 0, "ptr", 0)
            return ""
        return buf
    }

    static HandoffUpload(ctx, req) {
        dirs := DataRoutes.Dirs(ctx, req)
        if (Type(dirs) != "Map" || !dirs.Has("inbox"))
            return dirs
        body := req.body
        if (Type(body) != "Map" || !body.Has("name") || !body.Has("base64") || Type(body["name"]) != "String" || Type(body["base64"]) != "String")
            return Router.Err(400, "Envie {name, base64}.")
        if !Handoff.SafeName(body["name"])
            return Router.Err(400, "Nome de arquivo não permitido.")
        if (StrLen(body["base64"]) > DataRoutes.MaxUploadBytes * 4 // 3 + 16)
            return Router.Err(413, "Arquivo maior que 10 MB.")
        size := 0
        buf := DataRoutes.Base64Decode(body["base64"], &size)
        if !IsObject(buf)
            return Router.Err(400, "Conteúdo base64 inválido.")
        r := Handoff.WriteAtomic(dirs["inbox"], body["name"], buf, size, DataRoutes.MaxUploadBytes)
        switch r {
            case "":
                return Router.Res(200, Map("name", body["name"], "size", size))
            case "grande":
                return Router.Err(413, "Arquivo maior que 10 MB.")
            case "existe":
                return Router.Err(409, "Já existe um arquivo com esse nome.")
            case "invalido":
                return Router.Err(400, "Nome de arquivo não permitido.")
        }
        ctx.Log("upload para " req.params[1] ": " r)
        return Router.Err(500, "Não foi possível gravar o arquivo.")
    }

    static HandoffMove(ctx, req) {
        dirs := DataRoutes.Dirs(ctx, req)
        if (Type(dirs) != "Map" || !dirs.Has("inbox"))
            return dirs
        bad := Router.CheckBody(req.body, ["from", "to", "name"])
        if IsObject(bad)
            return bad
        b := req.body
        for k in ["from", "to", "name"] {
            if (!b.Has(k) || Type(b[k]) != "String")
                return Router.Err(400, "Pasta ou arquivo inválido.")
        }
        if (!Router.Has(Handoff.Folders, b["from"]) || !Router.Has(Handoff.Folders, b["to"]) || !Handoff.SafeName(b["name"]))
            return Router.Err(400, "Pasta ou arquivo inválido.")
        r := Handoff.Move(dirs, b["from"], b["to"], b["name"])
        switch r {
            case "":
                return Router.Ok()
            case "ausente":
                return Router.Err(404, "Arquivo não encontrado.")
            case "existe":
                return Router.Err(409, "Já existe um arquivo com esse nome no destino.")
            case "invalido":
                return Router.Err(400, "Pasta ou arquivo inválido.")
        }
        ctx.Log("movendo arquivo: " r)
        return Router.Err(500, "Não foi possível mover o arquivo.")
    }
}
