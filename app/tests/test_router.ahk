#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_runner.ahk"
#Include "%A_LineFile%\..\..\lib\core\router.ahk"

Test("router: rotas desconhecidas, overview e parametros numericos", RouterBasics)
Test("router: bots (view, start, stop, restart, erros 404/409/422)", RouterBots)
Test("router: ajustes do bot com validacao (400/404)", RouterBotSettings)
Test("router: executions, logs e alertas", RouterData)
Test("router: cadeias (400/404/409/200)", RouterChains)
Test("router: handoff (upload base64, move, limites)", RouterHandoff)
Test("router: system, settings e shutdown 202 antes de sair", RouterSystem)
Test("router: tema da janela (valida, salva e pinta a barra)", RouterWindowTheme)
Test("router: POST /api/clipboard grava na area de transferencia (400/413/200) sem registrar o texto", RouterClipboard)

; Raiz temporaria com contexto completo e bots falsos.
class RouterEnv {
    __New() {
        this.root := TempDir("rt")
        DirCreate(this.root "\config")
        this.pub := CapturePub()
        this.ctx := AppContext(this.root, this.pub)
        this.router := Router(this.ctx)
    }

    AddBot(id, body, extra := "") {
        WriteText(this.root "\bots\" id "\bot.ahk", "#Requires AutoHotkey v2.0`n" body)
        if (extra != "")
            WriteText(this.root "\bots\" id "\bot.json", extra)
        this.ctx.catalog.Refresh()
    }

    Call(method, path, query := "", body := "") {
        req := Map("method", method, "path", path)
        if IsObject(query)
            req["query"] := query
        req["body"] := body
        return this.router.HandleSync(req)
    }

    Close() {
        this.ctx.Shutdown()
    }
}

RouterBasics() {
    env := RouterEnv()
    AssertEq(env.Call("GET", "/api/nada")["status"], 404)
    AssertEq(env.Call("GET", "/fora")["status"], 404)
    AssertEq(env.Call("DELETE", "/api/bots")["status"], 404)
    AssertEq(env.Call("GET", "/api/overview", Map("days", 0))["status"], 400)
    AssertEq(env.Call("GET", "/api/overview", Map("days", "8"))["status"], 400)
    AssertEq(env.Call("GET", "/api/overview", Map("days", "abc"))["status"], 400)
    res := env.Call("GET", "/api/overview", Map("days", 3))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["days"].Length, 3)
    AssertEq(res["body"]["bots"].Length, 0)
    AssertEq(env.Call("GET", "/api/overview")["body"]["days"].Length, 7)
    env.Close()
}

RouterBots() {
    env := RouterEnv()
    env.AddBot("ok", 'FileAppend("ORCH_ITEMS 2``n", "*", "UTF-8-RAW")', '{"name":"Bot Ok","minutes_per_item":1.5,"logo":"ok-logo.png"}')
    env.AddBot("sl", "Sleep(60000)")
    res := env.Call("GET", "/api/bots")
    AssertEq(res["status"], 200)
    AssertEq(res["body"].Length, 2)
    v := res["body"][1]
    AssertEq(v["id"], "ok")
    AssertEq(v["path"], "ok", "so o nome da pasta")
    AssertEq(v["entry"], "bot.ahk")
    AssertTrue(v["running"] == JSON.false)
    AssertTrue(v["current"] == JSON.null)
    AssertTrue(v["last"] == JSON.null)
    AssertTrue(v["close_on_done"] == JSON.true)
    AssertEq(v["week"]["runs"], 0)
    AssertEq(v["week"]["gain_mode"], "")
    AssertFalse(v.Has("command"))
    AssertEq(v["logo"], "ok-logo.png")
    AssertTrue(res["body"][2]["logo"] == JSON.null, "sem logo: null")
    AssertEq(env.Call("POST", "/api/bots/zz/start")["status"], 404)
    AssertEq(env.Call("POST", "/api/bots/zz/stop")["status"], 409, "stop de bot que nao roda: 409")
    AssertEq(env.Call("POST", "/api/bots/zz/restart")["status"], 404)
    res := env.Call("POST", "/api/bots/ok/start")
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["execution"]["bot_id"], "ok")
    WaitFor(() => !env.ctx.runner.runs.Has("ok"), 15000)
    v := env.Call("GET", "/api/bots")["body"][1]
    AssertEq(v["last"]["status"], "success")
    AssertEq(v["week"]["runs"], 1)
    AssertEq(v["week"]["success_rate"], 1)
    AssertEq(v["week"]["minutes"], 3)
    AssertEq(v["week"]["gain_mode"], "medido")
    ; rodando
    AssertEq(env.Call("POST", "/api/bots/sl/start")["status"], 200)
    AssertEq(env.Call("POST", "/api/bots/sl/start")["status"], 409)
    cur := env.Call("GET", "/api/bots")["body"][2]
    AssertTrue(cur["running"] == JSON.true)
    AssertEq(cur["current"]["status"], "running")
    res := env.Call("POST", "/api/bots/sl/restart")
    AssertEq(res["status"], 200, "restart espera fechar e inicia de novo")
    AssertTrue(env.ctx.runner.runs.Has("sl"))
    AssertEq(env.Call("POST", "/api/bots/sl/stop")["status"], 200)
    WaitFor(() => !env.ctx.runner.runs.Has("sl"), 15000)
    ; infraestrutura
    FileDelete(env.root "\bots\ok\bot.ahk")
    res := env.Call("POST", "/api/bots/ok/start")
    AssertEq(res["status"], 422)
    AssertNotContains(res["body"]["error"], env.root)
    env.Close()
}

RouterBotSettings() {
    env := RouterEnv()
    env.AddBot("a", "x := 1")
    AssertEq(env.Call("PUT", "/api/bots/zz/settings", "", Map("minutes_saved", 1))["status"], 404)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("foo", 1))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("minutes_saved", -1))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("minutes_per_item", 100001))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("timeout_seconds", 604801))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("timeout_seconds", -1))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("timeout_seconds", "x"))["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", "texto")["status"], 400)
    res := env.Call("PUT", "/api/bots/a/settings", "", Map("minutes_saved", 5, "timeout_seconds", 0))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["minutes_saved"], 5)
    AssertEq(res["body"]["timeout_seconds"], 0)
    res := env.Call("PUT", "/api/bots/a/settings", "", Map("minutes_per_item", 2))
    AssertEq(res["body"]["minutes_saved"], 5, "ajustes anteriores continuam (merge)")
    AssertEq(res["body"]["minutes_per_item"], 2)
    AssertEq(env.Call("PUT", "/api/bots/a/settings", "", Map("timeout_seconds", 604800))["status"], 200)
    env.Close()
}

RouterData() {
    env := RouterEnv()
    AssertEq(env.Call("GET", "/api/executions", Map("limit", "abc"))["status"], 400)
    AssertEq(env.Call("GET", "/api/executions", Map("limit", "-1"))["status"], 400)
    AssertEq(env.Call("GET", "/api/executions")["body"].Length, 0)
    AssertEq(env.Call("GET", "/api/logs", Map("since", "x"))["status"], 400)
    AssertEq(env.Call("GET", "/api/logs", Map("execution", "1.5"))["status"], 400)
    env.ctx.store.AddLogs([Map("bot_id", "a", "message", "um"), Map("bot_id", "a", "message", "dois")])
    res := env.Call("GET", "/api/logs", Map("since", 1))
    AssertEq(res["body"].Length, 1)
    AssertEq(res["body"][1]["message"], "dois")
    a := env.ctx.store.RaiseAlert(Map("bot_id", "a", "kind", "k", "title", "t", "detail", "d"))
    AssertEq(env.Call("POST", "/api/alerts/0/ack")["status"], 400)
    AssertEq(env.Call("POST", "/api/alerts/abc/ack")["status"], 400)
    AssertEq(env.Call("POST", "/api/alerts/" a["id"] "/ack")["status"], 200)
    AssertTrue(env.Call("GET", "/api/alerts")["body"][1]["acked"] == JSON.true)
    AssertEq(env.Call("POST", "/api/alerts/ack-all")["status"], 200)
    env.Close()
}

RouterChains() {
    env := RouterEnv()
    env.AddBot("a", "Sleep(60000)")
    AssertEq(env.Call("GET", "/api/chains")["body"].Length, 0)
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "", "steps", ["a"]))["status"], 400)
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "x", "steps", []))["status"], 400)
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "x", "steps", ["zz"]))["status"], 400)
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "x", "steps", ["a"], "extra", 1))["status"], 400)
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "x", "steps", "a"))["status"], 400)
    res := env.Call("POST", "/api/chains", "", Map("name", "Fluxo", "steps", ["a"], "stop_on_error", JSON.true))
    AssertEq(res["status"], 200)
    id := res["body"]["id"]
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "fluxo", "steps", ["a"]))["status"], 409)
    AssertEq(env.Call("PUT", "/api/chains/cnao", "", Map("name", "n", "steps", ["a"]))["status"], 404)
    AssertEq(env.Call("PUT", "/api/chains/" id, "", Map("name", "Fluxo 2", "steps", ["a"]))["status"], 200)
    AssertEq(env.Call("GET", "/api/chains")["body"][1]["name"], "Fluxo 2")
    AssertEq(env.Call("POST", "/api/chains/cnao/run")["status"], 404)
    AssertEq(env.Call("DELETE", "/api/chains/cnao")["status"], 404)
    AssertEq(env.Call("GET", "/api/chain-runs", Map("limit", "x"))["status"], 400)
    res := env.Call("POST", "/api/chains/" id "/run")
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["status"], "running")
    AssertEq(env.Call("POST", "/api/chains/" id "/run")["status"], 409)
    AssertEq(env.Call("GET", "/api/chain-runs")["body"].Length, 1)
    AssertEq(env.Call("DELETE", "/api/chains/" id)["status"], 200)
    env.Close()
}

RouterHandoff() {
    env := RouterEnv()
    env.AddBot("a", "x := 1")
    AssertEq(env.Call("GET", "/api/handoff/zz")["status"], 404)
    res := env.Call("GET", "/api/handoff/a")
    AssertEq(res["status"], 200)
    AssertEq(res["body"].Length, 4)
    b64 := "aGVsbG8="
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "../x", "base64", b64))["status"], 400)
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "CON.txt", "base64", b64))["status"], 400)
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "ok.txt", "base64", "!!!"))["status"], 400)
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "ok.txt"))["status"], 400)
    res := env.Call("POST", "/api/handoff/a/upload", "", Map("name", "ok.txt", "base64", b64))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["size"], 5)
    AssertEq(FileRead(env.root "\handoff\a\inbox\ok.txt"), "hello")
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "ok.txt", "base64", b64))["status"], 409)
    big := "AAAA"
    while (StrLen(big) < 14000000)
        big .= big
    AssertEq(env.Call("POST", "/api/handoff/a/upload", "", Map("name", "grande.bin", "base64", big))["status"], 413)
    AssertFalse(FileExist(env.root "\handoff\a\inbox\grande.bin"))
    sum := env.Call("GET", "/api/handoff/a")["body"]
    AssertEq(sum[1]["count"], 1)
    AssertEq(sum[1]["files"][1]["name"], "ok.txt")
    mv := Map("from", "inbox", "to", "error", "name", "ok.txt")
    AssertEq(env.Call("POST", "/api/handoff/a/move", "", Map("from", "x", "to", "error", "name", "ok.txt"))["status"], 400)
    AssertEq(env.Call("POST", "/api/handoff/a/move", "", Map("from", "inbox", "to", "error", "name", "..\y"))["status"], 400)
    AssertEq(env.Call("POST", "/api/handoff/a/move", "", mv)["status"], 200)
    AssertEq(env.Call("POST", "/api/handoff/a/move", "", mv)["status"], 404)
    env.Call("POST", "/api/handoff/a/upload", "", Map("name", "ok.txt", "base64", b64))
    AssertEq(env.Call("POST", "/api/handoff/a/move", "", Map("from", "error", "to", "inbox", "name", "ok.txt"))["status"], 409)
    env.Close()
}

RouterSystem() {
    env := RouterEnv()
    flag := { shut: false, hid: false }
    env.ctx.shutdownFn := () => flag.shut := true
    env.ctx.hideFn := () => flag.hid := true
    env.ctx.webview2Version := "1.2.3"
    res := env.Call("GET", "/api/system")
    AssertEq(res["status"], 200)
    b := res["body"]
    for k in ["version", "started_at", "uptime_seconds", "ahk_found", "ahk_name", "ahk_version", "ahk_installed", "webview2_version",
            "bots", "running", "detail_retention_hours", "stats_days", "hourly_cost", "memory_mb", "inbox_retention_days",
            "persist_error", "config_warning"]
        AssertTrue(b.Has(k), "campo " k)
    AssertTrue(b["ahk_found"] == JSON.true)
    AssertEq(b["ahk_version"], A_AhkVersion)
    AssertEq(b["webview2_version"], "1.2.3")
    AssertEq(b["version"], "dev", "sem VERSION = pasta de desenvolvimento")
    env.ctx.version := "3.1.0"
    AssertEq(env.Call("GET", "/api/system")["body"]["version"], "3.1.0", "versão vem do VERSION da release")
    AssertTrue(b["memory_mb"] > 0)
    AssertEq(b["detail_retention_hours"], 24)
    for bad in [Map("hourly_cost", -1), Map("hourly_cost", 1000001), Map("hourly_cost", "10"), Map(), Map("outro", 1)]
        AssertEq(env.Call("PUT", "/api/system/settings", "", bad)["status"], 400)
    res := env.Call("PUT", "/api/system/settings", "", Map("hourly_cost", 42.5))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["hourly_cost"], 42.5)
    AssertEq(Config.Load(env.root).HourlyCost, 42.5, "gravou em orchestrator.json")
    AssertEq(env.Call("POST", "/api/window/hide")["status"], 200)
    res := env.Call("POST", "/api/shutdown")
    AssertEq(res["status"], 202, "responde 202")
    AssertFalse(flag.shut, "ainda nao saiu quando a resposta foi montada")
    AssertTrue(WaitFor(() => flag.shut, 2000), "encerra depois, num timer")
    AssertTrue(WaitFor(() => flag.hid, 2000))
    env.Close()
}

; Tema da janela: valida, salva em data\ui_prefs.json (sobrevive ao perfil apagado) e pinta a barra.
RouterWindowTheme() {
    env := RouterEnv()
    painted := []
    env.ctx.themeFn := (dark) => painted.Push(dark)
    AssertEq(env.Call("GET", "/api/window/theme")["body"]["theme"], "system", "padrao segue o Windows")
    for bad in [Map("theme", "azul", "effective", "dark"), Map("theme", "dark", "effective", "system"),
            Map("theme", "dark"), Map("theme", "dark", "effective", "dark", "x", 1), "texto"]
        AssertTrue(env.Call("PUT", "/api/window/theme", "", bad)["status"] >= 400, "recusa corpo invalido")
    AssertEq(painted.Length, 0, "corpo invalido nao pinta a barra")
    res := env.Call("PUT", "/api/window/theme", "", Map("theme", "light", "effective", "light"))
    AssertEq(res["status"], 200)
    AssertEq(painted.Length, 1)
    AssertFalse(painted[1], "tema claro => barra clara")
    AssertEq(UiPrefs.LoadTheme(env.ctx.cfg.DataDir), "light", "gravou a preferencia")
    AssertEq(env.Call("GET", "/api/window/theme")["body"]["theme"], "light")
    env.Call("PUT", "/api/window/theme", "", Map("theme", "system", "effective", "dark"))
    AssertTrue(painted[2], "sistema escuro => barra escura")
    FileAppend("{lixo", env.ctx.cfg.DataDir "\ui_prefs.json.bad")
    FileMove(env.ctx.cfg.DataDir "\ui_prefs.json.bad", env.ctx.cfg.DataDir "\ui_prefs.json", 1)
    AssertEq(UiPrefs.LoadTheme(env.ctx.cfg.DataDir), "system", "arquivo corrompido volta ao padrao")
    env.Close()
}

RouterClipboard() {
    env := RouterEnv()
    saved := ClipboardAll()
    try {
        tsv := "Codigo`tNome`r`nEX-0001`tAna Exemplo`r`n"
        r := env.Call("POST", "/api/clipboard", "", Map("text", tsv))
        AssertEq(r["status"], 200)
        AssertTrue(r["body"]["ok"])
        AssertEq(A_Clipboard, tsv, "texto na area de transferencia (CRLF e tab intactos)")
        AssertEq(env.Call("POST", "/api/clipboard", "", Map())["status"], 400, "sem text")
        AssertEq(env.Call("POST", "/api/clipboard", "", Map("text", 5))["status"], 400, "text nao string")
        AssertEq(env.Call("POST", "/api/clipboard", "", Map("text", "x", "extra", 1))["status"], 400, "campo desconhecido")
        AssertEq(env.Call("POST", "/api/clipboard", "", "texto")["status"], 400, "corpo nao e objeto")
        AssertEq(A_Clipboard, tsv, "recusas nao mexem na area de transferencia")
        big := env.Call("POST", "/api/clipboard", "", Map("text", Proc.Repeat("a", 1048577)))
        AssertEq(big["status"], 413, "acima de 1 MB")
        AssertEq(A_Clipboard, tsv, "413 nao mexe na area de transferencia")
    } finally {
        A_Clipboard := saved
        env.Close()
    }
}
