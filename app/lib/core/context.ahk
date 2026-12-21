#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\config.ahk"
#Include "%A_LineFile%\..\store.ahk"
#Include "%A_LineFile%\..\discovery.ahk"
#Include "%A_LineFile%\..\runner.ahk"
#Include "%A_LineFile%\..\panel_store.ahk"
#Include "%A_LineFile%\..\chains.ahk"
#Include "%A_LineFile%\..\handoff.ahk"
#Include "%A_LineFile%\..\applog.ahk"
#Include "%A_LineFile%\..\uiprefs.ahk"
#Include "%A_LineFile%\..\bot_config.ahk"
#Include "%A_LineFile%\..\update.ahk"
; Tudo o que o roteador precisa, montado em um unico lugar.

class AppContext {
    ; root: pasta do projeto. pub: objeto com Publish(kind, data) (a ponte com a interface).
    __New(root, pub := "", opts := "") {
        this.cfg := Config.Load(root)
        this.version := Updater.LocalVersion(root)   ; "" = pasta de desenvolvimento (sem release)
        this.pub := IsObject(pub) ? pub : NullPublisher()
        this.startedAt := Tempo.Epoch()
        this.webview2Version := ""
        this.shutdownFn := 0     ; chamado (depois da resposta) por POST /api/shutdown
        this.hideFn := 0         ; chamado por POST /api/window/hide
        this.themeFn := 0        ; chamado por PUT /api/window/theme com (escuro: true/false)
        this.uiTheme := UiPrefs.LoadTheme(this.cfg.DataDir)
        this.Logf := 0
        detailTtl := this.cfg.DetailRetentionSec
        this.store := Store({ dir: this.cfg.DataDir, detailTtlSec: detailTtl, statsDays: this.cfg.AggregateRetentionDays,
            logf: (t) => this.Log(t) })
        this.catalog := Catalog(this.cfg)
        cfgDir := this.cfg.DataDir "\bot_config"
        this.botConfig := BotConfigStore(cfgDir, SecretVault(CredManBackend(), DpapiBackend(cfgDir)))
        this.runner := Runner(this.cfg, this.store, this.pub, (id) => this.catalog.Lookup(id))
        this.runner.Logf := (t) => this.Log(t)
        this.cmdPending := Map()  ; botId -> {execId, id}: acao do operador esperando ACK (uma por bot)
        this.panelSend := (botId, cmd, args) => this.SendToBot(botId, cmd, args)   ; nunca bloqueia; false se a fila encheu
        this.panelKill := (botId) => this.runner.ForceStop(botId)
        this.runner.ConfigFor := (botId) => this.configFor(botId)
        this.runner.MissingFor := (botId) => this.missingLabels(botId)
        this.panels := PanelStore(this.pub)
        this.panels.Sender := (botId, cmd, args) => IsObject(this.panelSend) ? (this.panelSend)(botId, cmd, args) : false
        this.panels.Kill := (botId) => IsObject(this.panelKill) ? (this.panelKill)(botId) : false
        this.panels.Warn := (botId, execId, text) => this.runner.LogRun(Map("bot_id", botId, "id", execId), "WARN", text)
        this.panels.Logf := (t) => this.Log(t)
        this.runner.panels := this.panels
        this.chains := Chains(this.cfg, this.store, this.runner, this.pub, (id) => IsObject(this.catalog.Lookup(id)), (id) => this.catalog.HasUi(id))
        this.lastPrune := Tempo.Epoch()
        this.lastDiscovery := Tempo.Epoch()
    }

    ; Valores de configuracao entregues ao bot na primeira linha do stdin: padroes + salvos + texto dos segredos.
    ; Bot sem "settings" recebe um objeto vazio.
    configFor(botId) {
        bot := this.catalog.Lookup(botId)
        if (!IsObject(bot) || !IsObject(bot["settings"]))
            return Map()
        return this.botConfig.Effective(botId, bot["settings"])
    }

    ; Rotulos dos campos obrigatorios sem valor (segredo ilegivel conta como faltando). Vale para qualquer
    ; inicio de bot (rota, cadeia, agendamento).
    missingLabels(botId) {
        bot := this.catalog.Lookup(botId)
        if (!IsObject(bot) || !IsObject(bot["settings"]))
            return []
        labels := Map()
        for f in bot["settings"]["fields"]
            labels[f["id"]] := f["label"]
        out := []
        for id in this.botConfig.Missing(botId, bot["settings"], true)
            out.Push(labels[id])
        return out
    }

    SendToBot(botId, cmd, args) {
        try {
            this.runner.Send(botId, cmd, "", args)
            return true
        } catch as e {
            this.Log("painel: comando " cmd " não enviado (" (e is RunnerError ? e.kind : "erro") ")")
        }
        return false
    }

    Log(text) {
        if this.Logf
            (this.Logf)(text)
    }

    ; Limpeza ao iniciar e a cada 15 min; redescoberta de bots no intervalo configurado.
    Maintenance() {
        now := Tempo.Epoch()
        if (now - this.lastDiscovery >= this.cfg.DiscoveryIntervalSec) {
            this.lastDiscovery := now
            this.catalog.Refresh()
        }
        try {
            this.panels.Watch()
        } catch as e {
            this.Log("painel: manutenção falhou: " e.Message)
        }
        if (now - this.lastPrune >= 900)
            this.PruneNow()
    }

    PruneNow() {
        this.lastPrune := Tempo.Epoch()
        this.store.Prune()
        AppLog.Prune(this.cfg.DataDir, Tempo.Epoch())
        Handoff.Prune(this.cfg.HandoffDir, this.cfg.DetailRetentionSec, this.cfg.InboxRetentionSec, Tempo.Epoch())
    }

    ; Para tudo e grava os dados (ao encerrar).
    Shutdown() {
        this.chains.Close()
        this.runner.StopAll()
        if !WaitFor(() => this.runner.runs.Count = 0, Runner.ShutdownGraceMs + Runner.StopGraceMs + 2000)
            this.Log("encerramento: " this.runner.runs.Count " execução(ões) ainda ativa(s) no prazo")
        this.store.Close()
    }
}
