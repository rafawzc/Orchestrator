#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_commands.ahk"
#Include "%A_LineFile%\..\..\lib\core\bot_config.ahk"
; Passo 4 do painel: configuracao dos bots (GET/PUT /api/bots/{id}/config) e segredos (cofre).
; Todos os dados aqui sao inventados. O cofre dos testes e falso. Excecao: ConfigCredManRoundTrip grava de
; verdade no Credential Manager do usuario (alvo de teste, apagado no fim, mesmo se falhar) e ConfigDpapiRoundTrip
; usa o DPAPI real numa pasta temporaria.

Test("config: validacao do PUT contra o esquema (tipos, limites, enabled_if, desconhecidos)", ConfigValidation)
Test("config: segredo novo, mantido e apagado; GET nunca devolve o texto", ConfigSecretsViaRoutes)
Test("config: cofre principal falha e cai no DPAPI; falha total e de arquivo nao deixam nada parcial", ConfigVaultFailures)
Test("config: PUT com o bot rodando manda config e espera o ACK (200, 422, 504)", ConfigPutRunning)
Test("config: bot so com settings rodando grava sem ACK; recusa do bot nao repete o segredo", ConfigPutNoPanelAndRedaction)
Test("config: iniciar sem obrigatorios responde 422 com details e config_missing", ConfigStartMissing)
Test("config: linha config do spawn leva os segredos e nada vaza para logs ou arquivos", ConfigSpawnAndPrivacy)
Test("config: caractere de controle em segredo e texto e recusado e o texto sai correto no stdin", ConfigControlChars)
Test("config: DPAPI cifra em disco e volta igual", ConfigDpapiRoundTrip)
Test("config: cadeia nao roda bot com obrigatorio faltando (infra_error)", ConfigChainMissing)
Test("config: segredo ilegivel ou ausente no cofre bloqueia o inicio; rollback e remocao nao confundem ausente com erro", ConfigUnreadableSecret)
Test("config: segredo desabilitado por enabled_if nao e enviado ao bot", ConfigDisabledSecret)
Test("config: obrigatorio de texto salvo vazio conta como faltando; ids invalidos no cofre", ConfigEmptyRequiredAndIds)
Test("config: segundo PUT durante a espera do ACK responde 409", ConfigConcurrentPut)
Test("config: Credential Manager real (escrever, ler, apagar)", ConfigCredManRoundTrip)
Test("config: cofre com os backends reais informa o nome do backend usado", ConfigRealVaultNames)

CfgSecret := "S3nh@-Teste-9z"

CfgSettings() => '{"fields":['
    . '{"id":"cc","type":"text","label":"Cópia","max_length":30},'
    . '{"id":"modo","type":"select","label":"Modo","required":true,"default":"rascunho","options":[{"value":"rascunho","label":"Rascunho"},{"value":"enviar","label":"Enviar"}]},'
    . '{"id":"atraso","type":"number","label":"Atraso","integer":true,"min":1,"max":60,"default":5},'
    . '{"id":"inicio","type":"date","label":"Início","default":"today","min_date":"2020-01-01"},'
    . '{"id":"auto","type":"checkbox","label":"Automático"},'
    . '{"id":"pausa","type":"number","label":"Pausa","min":0,"max":10,"default":3,"enabled_if":{"field":"auto","equals":true}},'
    . '{"id":"obs","type":"textarea","label":"Obs","max_length":50},'
    . '{"id":"nome","type":"text","label":"Nome","required":true},'
    . '{"id":"senha","type":"secret","label":"Senha","required":true,"max_length":20}]}'

CfgNormalized() => PanelSchema.Check(JSON.parse('{"id":"x","name":"X","settings":' CfgSettings() '}', true))["settings"]

class FakeBackend {
    __New(name) {
        this.Name := name
        this.data := Map()
        this.fail := false
        this.failRead := false
    }
    Write(botId, field, text) {
        if this.fail
            throw Error("bloqueado")
        this.data[botId "/" field] := text
    }
    Read(botId, field) {
        if this.failRead
            throw Error("ilegivel")
        return this.data.Get(botId "/" field, "")
    }
    Remove(botId, field) {
        if this.fail
            throw Error("bloqueado")
        this.data.Delete(botId "/" field)
    }
}

class CfgEnv extends CmdEnv {
    __New() {
        super.__New()
        this.cred := FakeBackend("credman")
        this.dpapi := FakeBackend("dpapi")
        this.ctx.botConfig.vault := SecretVault(this.cred, this.dpapi)
    }

    ; Bot eco (com painel) mais o bloco settings.
    AddCfgBot(id := "eco", fixture := "echo_bot.ahk") {
        spec := StrReplace(CmdBotJson(), '"id":"eco"', '"id":"' id '","settings":' CfgSettings())
        this.AddFixture(id, fixture, spec)
    }

    Put(id, values) => this.Call("PUT", "/api/bots/" id "/config", "", Map("values", values))
    Get(id) => this.Call("GET", "/api/bots/" id "/config")

    Full(extra := "") {
        v := Map("nome", "Ana", "senha", CfgSecret)
        if IsObject(extra) {
            for k, x in extra
                v[k] := x
        }
        return v
    }

    ; O bot grava received.txt enquanto o teste le: repete se houver conflito de acesso.
    Received(id) {
        loop 50 {
            try return super.Received(id)
            Sleep(20)
        }
        return super.Received(id)
    }

    SavedFile(id) => FileExist(this.root "\data\bot_config\" id ".json") ? FileRead(this.root "\data\bot_config\" id ".json", "UTF-8") : ""
}

CfgFields(res) {
    out := Map()
    for d in res["body"]["details"]
        out[d["field"]] := d["message"]
    return out
}

ConfigValidation() {
    schema := CfgNormalized()
    saved := Map()
    ok := BotConfig.Plan(schema, saved, Map("nome", "Ana", "senha", "abc", "atraso", 7, "auto", 1, "pausa", 2))
    AssertEq(ok["details"].Length, 0)
    AssertEq(ok["values"]["atraso"], 7)
    AssertEq(ok["values"]["pausa"], 2, "pausa vale com auto ligado")
    AssertEq(ok["secrets"]["senha"]["op"], "set")
    AssertFalse(ok["values"].Has("modo"), "ausente = padrao (nada gravado)")
    AssertFalse(ok["values"].Has("inicio"))
    off := BotConfig.Plan(schema, saved, Map("nome", "Ana", "senha", "abc", "pausa", 99))
    AssertEq(off["details"].Length, 0, "pausa desabilitada nao e validada")
    AssertFalse(off["values"].Has("pausa"))
    bad := [Map("atraso", 0), Map("atraso", 61), Map("atraso", 1.5), Map("atraso", "x"), Map("modo", "zzz"), Map("inicio", "2019-01-01"),
        Map("inicio", "ontem"), Map("cc", RepChar("x", 31)), Map("cc", "a`nb"), Map("obs", RepChar("x", 51)), Map("auto", "sim"),
        Map("auto", 1, "pausa", 11), Map("cc", Map("a", 1)), Map("senha", RepChar("x", 21)), Map("senha", 5), Map("senha", Map("x", 1))]
    for extra in bad {
        body := Map("nome", "Ana", "senha", "abc")
        for k, v in extra
            body[k] := v
        AssertTrue(BotConfig.Plan(schema, saved, body)["details"].Length > 0, "invalido #" A_Index)
    }
    AssertEq(BotConfig.Plan(schema, saved, Map())["details"].Length, 0, "obrigatorios vazios nao bloqueiam o salvar")
    AssertEq(BotConfig.Unknown(schema, Map("nome", "a", "zzz", 1)), "zzz")
    ; texto vazio explicito vale (nao volta ao padrao); segredo ja salvo satisfaz required
    saved2 := Map("senha", Map("has_value", JSON.true, "store", "credman"))
    keep := BotConfig.Plan(schema, saved2, Map("nome", "Ana", "cc", ""))
    AssertEq(keep["details"].Length, 0)
    AssertEq(keep["values"]["cc"], "")
    AssertFalse(keep["secrets"].Has("senha"))
    ; required = obrigatorio para INICIAR, nao para salvar: apagar/esvaziar e aceito
    clear := BotConfig.Plan(schema, saved2, Map("nome", "Ana", "senha", Map("clear", JSON.true)))
    AssertEq(clear["details"].Length, 0, "apagar segredo obrigatorio e aceito")
    AssertEq(clear["secrets"]["senha"]["op"], "clear")
    blank := BotConfig.Plan(schema, saved2, Map("nome", "", "senha", Map("clear", JSON.true)))
    AssertEq(blank["details"].Length, 0, "texto obrigatorio vazio e aceito")
    AssertEq(blank["values"]["nome"], "")
    ; efetivos: padroes, data de hoje, enabled_if
    eff := BotConfig.Build(schema, Map("auto", 0, "pausa", 9), (id, on) => "")
    AssertEq(eff["modo"], "rascunho")
    AssertEq(eff["inicio"], FormatTime(A_Now, "yyyy-MM-dd"))
    AssertEq(eff["pausa"], 3, "desabilitado envia o padrao")
    AssertEq(BotConfig.Missing(schema, Map()).Length, 2)
}

ConfigSecretsViaRoutes() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    AssertEq(env.Get("fantasma")["status"], 404)
    env.AddBot("sem", "Sleep(10)", '{"id":"sem","name":"Sem"}')
    AssertEq(env.Get("sem")["status"], 404, "sem settings")
    AssertEq(env.Put("sem", Map())["status"], 404)
    res := env.Get("eco")
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["schema"]["fields"].Length, 9)
    AssertEq(res["body"]["values"]["modo"], "rascunho")
    AssertTrue(res["body"]["values"]["senha"]["has_value"] == JSON.false)
    AssertEq(res["body"]["missing"].Length, 2)
    AssertEq(env.Call("PUT", "/api/bots/eco/config", "", "x")["status"], 400)
    AssertEq(env.Call("PUT", "/api/bots/eco/config", "", Map("values", Map(), "x", 1))["status"], 400)
    AssertEq(env.Put("eco", Map("zzz", 1))["status"], 400, "campo desconhecido")
    res := env.Put("eco", Map("nome", "Ana"))
    AssertEq(res["status"], 200, "required vazio salva")
    AssertEq(res["body"]["missing"].Length, 1)
    AssertEq(res["body"]["missing"][1], "senha")
    res := env.Put("eco", Map("nome", "Ana", "cc", Map("x", 1)))
    AssertEq(res["status"], 422, "tipo invalido continua recusado")
    res := env.Put("eco", env.Full(Map("cc", "x@y.com", "atraso", 9)))
    AssertEq(res["status"], 200)
    AssertTrue(res["body"]["values"]["senha"]["has_value"] == JSON.true)
    AssertEq(res["body"]["values"]["cc"], "x@y.com")
    AssertEq(res["body"]["values"]["atraso"], 9)
    AssertEq(res["body"]["missing"].Length, 0)
    AssertNotContains(Jsn.Dump(res["body"]), CfgSecret)
    AssertNotContains(Jsn.Dump(env.Get("eco")["body"]), CfgSecret)
    AssertNotContains(env.SavedFile("eco"), CfgSecret)
    AssertContains(env.SavedFile("eco"), '"store":"credman"')
    AssertEq(env.cred.data["eco/senha"], CfgSecret, "texto so no cofre")
    ; ausente mantem
    res := env.Put("eco", Map("nome", "Bia", "cc", "x@y.com"))
    AssertEq(res["status"], 200)
    AssertEq(env.cred.data["eco/senha"], CfgSecret)
    AssertTrue(res["body"]["values"]["senha"]["has_value"] == JSON.true)
    AssertEq(res["body"]["values"]["atraso"], 5, "campo ausente volta ao padrao")
    ; vazio mantem, {"has_value":true} mantem
    AssertEq(env.Put("eco", Map("nome", "Bia", "senha", ""))["status"], 200)
    AssertEq(env.cred.data["eco/senha"], CfgSecret)
    ; troca
    AssertEq(env.Put("eco", Map("nome", "Bia", "senha", "outra-9"))["status"], 200)
    AssertEq(env.cred.data["eco/senha"], "outra-9")
    ; apagar um obrigatorio e aceito: o segredo some e o bot passa a constar em missing (bloqueia so o iniciar)
    res := env.Put("eco", Map("nome", "Bia", "senha", Map("clear", JSON.true)))
    AssertEq(res["status"], 200)
    AssertFalse(env.cred.data.Has("eco/senha"), "segredo apagado do cofre")
    AssertTrue(res["body"]["values"]["senha"]["has_value"] == JSON.false)
    AssertEq(res["body"]["missing"][1], "senha")
    ; texto obrigatorio esvaziado tambem salva e volta a constar em missing
    res := env.Put("eco", Map("nome", "", "senha", "outra-9"))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["missing"][1], "nome")
    env.Close()
}


ConfigVaultFailures() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    env.cred.fail := true
    res := env.Put("eco", env.Full())
    AssertEq(res["status"], 200)
    AssertContains(env.SavedFile("eco"), '"store":"dpapi"')
    AssertEq(env.dpapi.data["eco/senha"], CfgSecret, "caiu no DPAPI")
    AssertEq(env.ctx.botConfig.Effective("eco", env.ctx.catalog.Lookup("eco")["settings"])["senha"], CfgSecret)
    ; os dois falham: 500 e o que existia continua
    before := env.SavedFile("eco")
    env.dpapi.fail := true
    res := env.Put("eco", env.Full(Map("senha", "nova-1", "cc", "mudou")))
    AssertEq(res["status"], 500)
    AssertEq(env.SavedFile("eco"), before)
    AssertNotContains(Jsn.Dump(res["body"]), "nova-1")
    ; falha no JSON (caminho ocupado por uma pasta): o segredo novo volta ao antigo
    env.cred.fail := false
    env.dpapi.fail := false
    env.dpapi.data.Delete("eco/senha")
    AssertEq(env.Put("eco", env.Full())["status"], 200)
    saved := env.SavedFile("eco")
    DirCreate(env.root "\data\bot_config\eco.json.tmp")  ; o arquivo temporario nao pode ser criado
    res := env.Put("eco", env.Full(Map("senha", "nova-2")))
    AssertEq(res["status"], 500)
    AssertEq(env.cred.data["eco/senha"], CfgSecret, "segredo restaurado")
    AssertEq(env.SavedFile("eco"), saved, "JSON antigo intacto")
    DirDelete(env.root "\data\bot_config\eco.json.tmp")
    env.Close()
}

ConfigPutRunning() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    AssertEq(env.Put("eco", env.Full())["status"], 200)
    AssertTrue(env.StartBot("eco"))
    AssertContains(env.Received("eco"), '"cmd":"config"')
    res := env.Put("eco", env.Full(Map("cc", "novo@teste.com")))
    AssertEq(res["status"], 200)
    AssertEq(res["body"]["values"]["cc"], "novo@teste.com")
    lines := StrSplit(Trim(env.Received("eco"), "`n"), "`n")
    AssertEq(lines.Length, 2, "config inicial + config do PUT")
    AssertContains(lines[2], '"cmd":"config"')
    AssertContains(lines[2], '"cc":"novo@teste.com"')
    AssertContains(lines[2], CfgSecret, "segredo resolvido do cofre vai ao bot")
    ; o bot recusa (o eco recusa quando a linha tem "recusar")
    res := env.Put("eco", env.Full(Map("cc", "recusar")))
    AssertEq(res["status"], 422)
    AssertEq(res["body"]["error"], "O bot recusou a configuração.", "mensagem fixa, nunca o texto do bot")
    AssertContains(env.SavedFile("eco"), "novo@teste.com", "nada gravado na recusa")
    AssertNotContains(env.SavedFile("eco"), "recusar")
    ; sem ACK: 504
    env.ctx.runner.Stop("eco")
    WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000)
    EnvSet("TEST_NOACK", "1")
    AssertTrue(env.StartBot("eco"))
    EnvSet("TEST_NOACK", "")
    old := ConfigRoutes.AckTimeoutMs
    try {
        ConfigRoutes.AckTimeoutMs := 600
        res := env.Put("eco", env.Full(Map("cc", "timeout@teste.com")))
    } finally {
        ConfigRoutes.AckTimeoutMs := old
    }
    AssertEq(res["status"], 504)
    AssertNotContains(env.SavedFile("eco"), "timeout@teste.com")
    AssertFalse(ConfigRoutes.Pending.Has("eco"), "pendencia liberada")
    env.Close()
}

ConfigPutNoPanelAndRedaction() {
    env := CfgEnv()
    spec := '{"id":"so","name":"So","settings":' CfgSettings() '}'
    src := FileRead(A_LineFile "\..\fixtures\echo_bot.ahk", "UTF-8")
    env.AddBot("so", src, spec)
    AssertEq(env.Put("so", env.Full())["status"], 200)
    env.ctx.runner.Start("so")
    AssertTrue(WaitFor(() => InStr(env.Received("so"), '"cmd":"config"'), 15000))
    res := env.Put("so", env.Full(Map("cc", "sem@painel.com")))
    AssertEq(res["status"], 200, "sem painel nao ha ACK a esperar")
    AssertTrue(WaitFor(() => InStr(env.Received("so"), "sem@painel.com"), 5000), "config enviado mesmo assim")
    env.ctx.runner.Stop("so")
    WaitFor(() => !env.ctx.runner.runs.Has("so"), 15000)
    ; recusa do bot que cita o segredo: a resposta e fixa e nao repete nada
    box := { res: "" }
    bot := env.ctx.catalog.Lookup("so")
    ConfigRoutes.Pending["so"] := true
    pend := { ctx: env.ctx, bot: bot, plan: Map(), cmdId: 1, respond: (r) => box.res := r, done: false }
    ConfigRoutes.Acked(pend, Map("ok", false, "data", "", "error", "senha " CfgSecret " invalida"))
    AssertEq(box.res["status"], 422)
    AssertEq(box.res["body"]["error"], "O bot recusou a configuração.")
    AssertFalse(ConfigRoutes.Pending.Has("so"))
    ; excecao inesperada ao gravar: o PUT ainda recebe resposta (500)
    box.res := ""
    pend := { ctx: env.ctx, bot: bot, plan: "", cmdId: 1, respond: (r) => box.res := r, done: false }
    ConfigRoutes.Acked(pend, Map("ok", true, "data", "", "error", ""))
    AssertEq(box.res["status"], 500)
    env.Close()
}

ConfigStartMissing() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    v := env.Call("GET", "/api/bots")["body"][1]
    AssertTrue(v["has_settings"] == JSON.true)
    AssertEq(v["config_missing"].Length, 2)
    res := env.Call("POST", "/api/bots/eco/start")
    AssertEq(res["status"], 422)
    AssertEq(res["body"]["error"], "Preencha as configurações obrigatórias.")
    AssertEq(res["body"]["details"].Length, 2)
    AssertEq(res["body"]["details"][1]["field"], "nome")
    AssertEq(res["body"]["details"][1]["label"], "Nome")
    AssertFalse(env.ctx.runner.runs.Has("eco"), "nao iniciou")
    AssertEq(env.Call("POST", "/api/bots/eco/restart")["status"], 422)
    AssertEq(env.Put("eco", env.Full())["status"], 200)
    AssertEq(env.Call("GET", "/api/bots")["body"][1]["config_missing"].Length, 0)
    AssertEq(env.Call("POST", "/api/bots/eco/start")["status"], 200)
    WaitFor(() => env.ctx.panels.Session("eco") = "running", 15000)
    env.Close()
}

; Varre os bytes de um arquivo procurando o texto em UTF-8 e em UTF-16.
FileHasText(path, text) {
    size := FileGetSize(path)
    buf := FileRead(path, "RAW")
    u8 := Buffer(StrPut(text, "UTF-8") - 1)
    StrPut(text, u8, "UTF-8")
    u16 := Buffer(StrLen(text) * 2)
    StrPut(text, u16, StrLen(text), "UTF-16")
    return BufHas(buf, size, u8) || BufHas(buf, size, u16)
}

BufHas(buf, size, needle) {
    n := needle.Size
    i := 0
    while (i + n <= size) {
        if (DllCall("ntdll\RtlCompareMemory", "Ptr", buf.Ptr + i, "Ptr", needle, "UPtr", n, "UPtr") = n)
            return true
        i += 1
    }
    return false
}

ConfigSpawnAndPrivacy() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    AssertEq(env.Put("eco", env.Full(Map("cc", "x@y.com")))["status"], 200)
    AssertTrue(env.StartBot("eco"))
    first := StrSplit(Trim(env.Received("eco"), "`n"), "`n")[1]
    AssertContains(first, '"cmd":"config","id":1')
    AssertContains(first, '"senha":"' CfgSecret '"', "segredo na primeira linha")
    AssertContains(first, '"cc":"x@y.com"')
    AssertContains(first, '"modo":"rascunho"', "padroes entram")
    env.ctx.runner.Stop("eco")
    WaitFor(() => !env.ctx.runner.runs.Has("eco"), 15000)
    all := ""
    for l in env.ctx.store.Logs(Map("limit", 2000))
        all .= l["message"] "`n"
    env.ctx.store.Close()
    for root in [env.root "\data", env.root "\config"] {
        loop files, root "\*", "FR" {
            AssertFalse(FileHasText(A_LoopFilePath, CfgSecret), "segredo em arquivo " A_LoopFileName)
        }
    }
    AssertNotContains(all, CfgSecret)
    AssertNotContains(Jsn.Dump(env.ctx.store.LastExecution("eco")), CfgSecret)
    AssertNotContains(Jsn.Dump(env.pub.events), CfgSecret)
}

ConfigControlChars() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    res := env.Put("eco", env.Full(Map("senha", "ab" Chr(1) "cd")))
    AssertEq(res["status"], 422)
    AssertEq(CfgFields(res)["senha"], "Contém caractere de controle.")
    AssertNotContains(Jsn.Dump(res["body"]), "ab")
    AssertEq(env.Put("eco", env.Full(Map("cc", "a" Chr(2) "b")))["status"], 422)
    AssertEq(env.Put("eco", env.Full(Map("senha", "ab" Chr(127) "cd")))["status"], 422)
    AssertEq(env.SavedFile("eco"), "")
    ; texto multilinha valido chega inteiro, em uma linha so
    res := env.Put("eco", env.Full(Map("obs", "linha1`nlinha2`ttab")))
    AssertEq(res["status"], 200)
    AssertTrue(env.StartBot("eco"))
    lines := StrSplit(Trim(env.Received("eco"), "`n"), "`n")
    AssertContains(lines[1], '"obs":"linha1\nlinha2\ttab"')
    env.Close()
}

ConfigDpapiRoundTrip() {
    dir := TempDir("dp")
    b := DpapiBackend(dir)
    b.Write("bot_a", "senha", CfgSecret)
    b.Write("bot_a", "outra", "segunda-1")
    AssertEq(b.Read("bot_a", "senha"), CfgSecret)
    AssertEq(b.Read("bot_a", "outra"), "segunda-1")
    AssertEq(b.Read("bot_a", "nada"), "")
    AssertEq(b.Read("bot_b", "senha"), "")
    path := dir "\bot_a.secrets"
    AssertTrue(FileExist(path) != "")
    AssertFalse(FileHasText(path, CfgSecret), "nada em claro")
    b.Remove("bot_a", "senha")
    AssertEq(b.Read("bot_a", "senha"), "")
    AssertEq(b.Read("bot_a", "outra"), "segunda-1")
    b.Remove("bot_a", "outra")
    AssertFalse(FileExist(path), "arquivo some quando esvazia")
    try {
        b.Write("../x", "f", "t")
        AssertTrue(false, "id invalido")
    }
}

ConfigCredManRoundTrip() {
    b := CredManBackend()
    bot := "__orch_teste_" A_TickCount
    try {
        try {
            b.Write(bot, "senha", CfgSecret)
        } catch as e {
            Say("    (Credential Manager indisponivel nesta maquina, teste pulado: " e.Message ")")
            return
        }
        AssertEq(b.Read(bot, "senha"), CfgSecret, "ida e volta")
        b.Write(bot, "senha", "troca-ç-ã-1")
        AssertEq(b.Read(bot, "senha"), "troca-ç-ã-1", "sobrescreve, unicode")
        b.Remove(bot, "senha")
        AssertEq(b.Read(bot, "senha"), "", "apagado")
        b.Remove(bot, "senha")  ; apagar de novo nao e erro
    } finally {
        try b.Remove(bot, "senha")
    }
}

; Regressao: o nome do backend era so estatico e o cofre real lancava PropertyError ao gravar o segredo.
ConfigRealVaultNames() {
    dir := TempDir("vaultnames")
    bot := "__orch_teste_" A_TickCount
    cred := CredManBackend()
    dpapi := DpapiBackend(dir)
    vault := SecretVault(cred, dpapi)
    try {
        AssertEq(cred.Name, "credman")
        AssertEq(dpapi.Name, "dpapi")
        try {
            where := vault.Set(bot, "senha", CfgSecret)
        } catch as e {
            Say("    (cofre indisponivel nesta maquina, teste pulado: " e.Message ")")
            return
        }
        AssertTrue(where = "credman" || where = "dpapi", "nome do backend: " where)
        AssertEq(vault.Get(bot, "senha", where), CfgSecret, "le de volta")
    } finally {
        try cred.Remove(bot, "senha")
        try dpapi.Remove(bot, "senha")
    }
}

ConfigChainMissing() {
    env := CfgEnv()
    spec := '{"id":"so","name":"So","settings":' CfgSettings() '}'
    env.AddBot("so", FileRead(A_LineFile "\..\fixtures\echo_bot.ahk", "UTF-8"), spec)
    ch := env.ctx.chains.Save(Map("name", "Solo", "steps", ["so"], "stop_on_error", 1))
    env.ctx.chains.Run(ch["id"])
    AssertTrue(WaitFor(() => (r := env.ctx.store.ChainRuns("", 5)) && r.Length && r[1]["status"] != "running", 15000))
    cr := env.ctx.store.ChainRuns()[1]
    AssertEq(cr["steps"][1]["status"], "infra_error")
    AssertContains(cr["error"], "Nome")
    AssertContains(cr["error"], "Senha")
    AssertFalse(env.ctx.runner.runs.Has("so"), "nao iniciou")
    ; com tudo preenchido a cadeia roda
    AssertEq(env.Put("so", env.Full())["status"], 200)
    env.ctx.chains.Run(ch["id"])
    AssertTrue(WaitFor(() => env.ctx.runner.runs.Has("so"), 15000), "iniciou")
    env.ctx.runner.Stop("so")
    WaitFor(() => !env.ctx.runner.runs.Has("so"), 15000)
    env.Close()
}

ConfigUnreadableSecret() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    AssertEq(env.Put("eco", env.Full())["status"], 200)
    schema := env.ctx.catalog.Lookup("eco")["settings"]
    ; has_value mas ausente no cofre: conta como faltando e o inicio e recusado
    env.cred.data.Delete("eco/senha")
    AssertEq(env.ctx.botConfig.Missing("eco", schema, true)[1], "senha")
    AssertEq(env.ctx.botConfig.Missing("eco", schema).Length, 0, "listagem e barata: nao le o cofre")
    res := env.Call("POST", "/api/bots/eco/start")
    AssertEq(res["status"], 422)
    AssertFalse(env.ctx.runner.runs.Has("eco"))
    ; ilegivel (erro de leitura): idem, e a montagem da config lanca
    env.cred.data["eco/senha"] := CfgSecret
    env.cred.failRead := true
    env.dpapi.failRead := true
    AssertEq(env.Call("POST", "/api/bots/eco/start")["status"], 422)
    try {
        env.ctx.configFor("eco")
        AssertTrue(false, "devia lancar")
    }
    try {
        env.ctx.runner.Start("eco")
        AssertTrue(false, "devia recusar")
    } catch as e {
        AssertEq(e.kind, "config_missing")
    }
    ; rollback: valor antigo ilegivel nao e restaurado nem apagado
    cfgStore := env.ctx.botConfig
    cfgStore.Rollback("eco", [Map("id", "senha", "old", "", "known", false)])
    AssertEq(env.cred.data["eco/senha"], CfgSecret, "nao apagou o que nao conseguiu ler")
    cfgStore.Rollback("eco", [Map("id", "senha", "old", "", "known", true)])
    AssertFalse(env.cred.data.Has("eco/senha"), "antigo conhecido como ausente: apaga o novo")
    ; remocao que falha nao e dada como feita
    env.cred.failRead := false
    env.dpapi.failRead := false
    env.cred.data["eco/senha"] := CfgSecret
    env.cred.fail := true
    env.dpapi.fail := true
    try {
        cfgStore.vault.Delete("eco", "senha")
        AssertTrue(false, "devia lancar")
    }
    try {
        cfgStore.vault.Delete("eco", "senha", "credman")
        AssertTrue(false, "devia lancar com a remocao do store registrado falhando")
    }
    AssertEq(env.cred.data["eco/senha"], CfgSecret)
    env.Close()
}

ConfigDisabledSecret() {
    spec := '{"fields":[{"id":"usar","type":"checkbox","label":"Usar"},'
        . '{"id":"chave","type":"secret","label":"Chave","enabled_if":{"field":"usar","equals":true}}]}'
    schema := PanelSchema.Check(JSON.parse('{"id":"x","name":"X","settings":' spec '}', true))["settings"]
    fn := (id, on) => on ? "segredo" : ""
    AssertEq(BotConfig.Build(schema, Map("usar", 0), fn)["chave"], "", "desabilitado: nada para o bot")
    AssertEq(BotConfig.Build(schema, Map("usar", 1), fn)["chave"], "segredo")
    env := CfgEnv()
    env.AddBot("sec", "Sleep(10)", '{"id":"sec","name":"Sec","settings":' spec '}')
    AssertEq(env.Put("sec", Map("usar", 1, "chave", CfgSecret))["status"], 200)
    AssertEq(env.ctx.configFor("sec")["chave"], CfgSecret)
    AssertEq(env.Put("sec", Map("usar", 0))["status"], 200)
    AssertEq(env.ctx.configFor("sec")["chave"], "", "guardado, mas nao enviado")
    AssertEq(env.cred.data["sec/chave"], CfgSecret, "continua no cofre")
    pub := env.Get("sec")["body"]["values"]["chave"]
    AssertTrue(pub["has_value"] == JSON.true)
    ; segredo desabilitado enviado no PUT e ignorado
    AssertEq(env.Put("sec", Map("usar", 0, "chave", "outro-1"))["status"], 200)
    AssertEq(env.cred.data["sec/chave"], CfgSecret)
    env.Close()
}

ConfigEmptyRequiredAndIds() {
    schema := CfgNormalized()
    saved := Map("nome", "", "senha", Map("has_value", JSON.true, "store", "credman"))
    AssertEq(BotConfig.Missing(schema, saved)[1], "nome", "texto obrigatorio salvo vazio = faltando")
    AssertEq(BotConfig.Missing(schema, Map("nome", "Ana", "senha", saved["senha"])).Length, 0)
    for pair in [["../x", "senha"], ["", "senha"], ["a b", "senha"], ["bot", "Senha"], ["bot", "1x"], ["bot", ""], [RepChar("a", 65), "senha"]] {
        try {
            CredManBackend.Target(pair[1], pair[2])
            AssertTrue(false, "aceitou id invalido #" A_Index)
        }
    }
    AssertEq(CredManBackend.Target("bot_pix-V2", "cob_senha"), "OrchestratorV2/bot_pix-V2/cob_senha")
}

ConfigConcurrentPut() {
    env := CfgEnv()
    env.AddCfgBot("eco")
    AssertEq(env.Put("eco", env.Full())["status"], 200)
    EnvSet("TEST_NOACK", "1")
    AssertTrue(env.StartBot("eco"))
    EnvSet("TEST_NOACK", "")
    old := ConfigRoutes.AckTimeoutMs
    box := { res: "" }
    try {
        ConfigRoutes.AckTimeoutMs := 1500
        env.router.Handle(Map("method", "PUT", "path", "/api/bots/eco/config", "body", Map("values", env.Full(Map("cc", "um@teste.com")))), (r) => box.res := r)
        AssertTrue(ConfigRoutes.Pending.Has("eco"), "primeiro PUT esperando o ACK")
        AssertEq(env.Put("eco", env.Full(Map("cc", "dois@teste.com")))["status"], 409)
        AssertTrue(WaitFor(() => IsObject(box.res), 5000))
    } finally {
        ConfigRoutes.AckTimeoutMs := old
    }
    AssertEq(box.res["status"], 504)
    AssertFalse(ConfigRoutes.Pending.Has("eco"))
    AssertNotContains(env.SavedFile("eco"), "teste.com")
    env.Close()
}
