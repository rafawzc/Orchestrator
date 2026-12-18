#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\router.ahk"
#Include "%A_LineFile%\..\panel_batch.ahk"
; Liga as mensagens do WebView2 ao roteador (contrato em docs\BRIDGE.md).
;
;   JS -> AHK  {kind:"req", id, method, path, query, body}
;   AHK -> JS  {kind:"res", id, status, body}
;   AHK -> JS  {kind:"event", type:"execution"|"progress"|"alert"|"chain"|"system", data}
;   AHK -> JS  {kind:"event", type:"logs", data:[LogEntry, ...]}  (lotes de ate 200, a cada ~300 ms)
;   AHK -> JS  {kind:"event", type:"panel", data:{bot_id, execution_id, seq_from, seq_to, resync?, ops}}  (~300 ms por painel)
;
; A ponte nao conhece o WebView2: recebe a funcao post(textoJson) que o entrega a pagina.
; E tambem o "publicador" (Publish) que o Runner, as cadeias e as rotas usam.

class Bridge {
    static LogFlushMs := 300
    static MaxLogsPerMessage := 200
    static MaxCommandMessageChars := 262144  ; POST /commands: ate 60 KB de comando mais o envelope
    static MaxMessageChars := 16 * 1024 * 1024  ; mensagens maiores nem sao analisadas

    __New(router := "", post := 0) {
        this.router := router
        this.post := post
        this.logBuf := []
        this.flushFn := ObjBindMethod(this, "FlushLogs")
        this.timerOn := false
        this.panelBatch := PanelBatcher()
        this.panelFn := ObjBindMethod(this, "FlushPanels")
        this.panelTimerOn := false
    }

    static Origin := "https://orchestrator.app/"

    ; Origem confiavel: so a pagina servida pelo host virtual do aplicativo.
    static TrustedSource(uri) => SubStr(uri, 1, StrLen(Bridge.Origin)) = Bridge.Origin

    ; Navegacao permitida: o proprio host virtual (https://orchestrator.app ou .../caminho).
    static TrustedNavigation(uri) => Bridge.TrustedSource(uri) || uri = RTrim(Bridge.Origin, "/")

    ; Mensagem recebida da pagina (texto JSON; aceita objeto ou texto JSON dentro de texto).
    OnRaw(text) {
        Critical "On"
        if (StrLen(text) > Bridge.MaxMessageChars) {
            this.Reject(text, "Mensagem grande demais.")
            return
        }
        if (StrLen(text) > Bridge.MaxCommandMessageChars && RegExMatch(text, '"path"\s*:\s*"/api/bots/[^"/]{1,200}/commands"')) {
            this.Reject(text, "Comando grande demais.", 413)  ; antes de analisar o JSON
            return
        }
        try {
            if (SubStr(LTrim(text), 1, 1) = '"')  ; a pagina postou um texto JSON em vez de um objeto
                text := JSON.parse("[" text "]")[1]
            msg := JSON.parse(text)
        } catch {
            this.Reject(text, "JSON inválido.")
            return
        }
        if (Type(msg) != "Map" || !msg.Has("kind") || msg["kind"] != "req" || !msg.Has("id"))
            return
        id := msg["id"]
        if (Type(msg.Get("method", "")) != "String" || Type(msg.Get("path", "")) != "String") {
            this.Reply(id, Router.Err(400, "Requisição inválida."))
            return
        }
        this.router.Handle(msg, (res) => this.Reply(id, res))
    }

    ; Mensagem inaproveitavel: se o id der para extrair, a pagina recebe 400 em vez de esperar o tempo limite.
    Reject(text, message, status := 400) {
        if RegExMatch(SubStr(text, 1, 4096), '"id"\s*:\s*(-?\d{1,15})\b', &m)
            this.Reply(Integer(m[1]), Router.Err(status, message))
    }

    Reply(id, res) {
        this.Send(Map("kind", "res", "id", id, "status", res["status"], "body", res["body"]))
    }

    ; Chamado pelo Runner, pelas cadeias e pelas rotas. Logs vao em lote; o resto, na hora
    ; (depois de entregar os logs pendentes, para manter a ordem).
    Publish(kind, data) {
        if (kind = "panel") {
            this.PublishPanel(data)
            return
        }
        if (kind = "log") {
            this.logBuf.Push(data)
            if (this.logBuf.Length >= Bridge.MaxLogsPerMessage)
                this.FlushLogs()
            else
                this.EnsureTimer()
            return
        }
        this.FlushLogs()
        if (kind = "execution" || kind = "chain")
            this.FlushPanels()  ; ordem: o fim da execucao nunca passa na frente das ultimas operacoes do painel
        this.Send(Map("kind", "event", "type", kind, "data", data))
    }

    ; Operacoes do painel (dado real, so para a UI): agrupadas por painel a cada ~300 ms (PanelBatcher).
    ; O conteudo nunca e registrado em log.
    PublishPanel(op) {
        this.panelBatch.Add(op)
        if this.panelTimerOn
            return
        this.panelTimerOn := true
        SetTimer(this.panelFn, -Bridge.LogFlushMs)
    }

    FlushPanels() {
        old := Critical("On")
        if this.panelTimerOn {
            SetTimer(this.panelFn, 0)
            this.panelTimerOn := false
        }
        try {
            for ev in this.panelBatch.Flush()
                this.Send(Map("kind", "event", "type", "panel", "data", ev))
        } catch {
            this.panelBatch.MarkLost()
            if IsObject(this.router)
                this.router.ctx.Log("ponte: falha ao enviar o lote do painel")  ; texto fixo: nunca o conteudo
        }
        Critical(old)
    }

    EnsureTimer() {
        if this.timerOn
            return
        this.timerOn := true
        SetTimer(this.flushFn, -Bridge.LogFlushMs)
    }

    FlushLogs() {
        if this.timerOn {
            SetTimer(this.flushFn, 0)
            this.timerOn := false
        }
        while (this.logBuf.Length > 0) {
            chunk := []
            while (this.logBuf.Length > 0 && chunk.Length < Bridge.MaxLogsPerMessage)
                chunk.Push(this.logBuf.RemoveAt(1))
            this.Send(Map("kind", "event", "type", "logs", "data", chunk))
        }
    }

    Send(obj) {
        if !this.post
            return
        try {
            (this.post)(Jsn.Dump(obj))
        } catch as e {
            if IsObject(this.router)
                this.router.ctx.Log("ponte: não foi possível enviar à interface: " e.Message)
        }
    }
}
