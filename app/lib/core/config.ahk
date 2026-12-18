#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Configuracao lida de config\orchestrator.json; todo campo ausente usa o padrao.

class Config {
    static FileName := "orchestrator.json"

    ; Campo JSON -> propriedade. Todos numericos, exceto ahk_caminhos.
    static NumericFields := Map(
        "porta", "Port",
        "descoberta_intervalo_segundos", "DiscoveryIntervalSec",
        "timeout_padrao_segundos", "DefaultTimeoutSec",
        "tolerancia_heartbeat_segundos", "HeartbeatToleranceSec",
        "espera_apos_done_segundos", "DoneGraceSec",
        "minutos_poupados_padrao", "DefaultMinutesSaved",
        "valor_hora_reais", "HourlyCost",
        "retencao_detalhes_horas", "DetailRetentionHours",
        "retencao_inbox_dias", "InboxRetentionDays",
        "retencao_resumo_dias", "AggregateRetentionDays"
    )

    static MaxDetailHours := 24
    static MaxAggregateDays := 7
    static MaxInboxDays := 7
    Warning := ""

    __New(root) {
        this.Root := root
        this.BotsDir := root "\bots"
        this.DataDir := root "\data"
        this.ConfigDir := root "\config"
        this.HandoffDir := root "\handoff"
        this.ToolsDir := root "\tools"
        this.ApplyDefaults()
    }

    ApplyDefaults() {
        this.Port := 8471
        this.DiscoveryIntervalSec := 30
        this.DefaultTimeoutSec := 3600
        this.HeartbeatToleranceSec := 180
        this.DoneGraceSec := 3
        this.DefaultMinutesSaved := 0
        this.HourlyCost := 0
        this.DetailRetentionHours := 24
        this.InboxRetentionDays := 7
        this.AggregateRetentionDays := 7
        this.AhkPaths := [
            "C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe",
            "C:\Program Files\AutoHotkey\v2\AutoHotkey.exe",
            "C:\Program Files\AutoHotkey\AutoHotkey64.exe",
            "C:\Program Files\AutoHotkey\AutoHotkey.exe"
        ]
    }

    ; Le config\orchestrator.json dentro de root. Arquivo ausente nao e erro; arquivo
    ; invalido e ignorado (valores padrao) e deixa um aviso em Warning.
    static Load(root) {
        cfg := Config(root)
        path := cfg.ConfigDir "\" Config.FileName
        if !FileExist(path)
            return cfg
        try {
            doc := Jsn.Load(Fs.ReadText(path))
            if (Type(doc) != "Map")
                throw Error("o conteúdo não é um objeto JSON")
            cfg.ReadFields(doc)
        } catch as e {
            cfg := Config(root)
            cfg.Warning := Config.FileName " inválido; usando valores padrão (" e.Message ")"
            return cfg
        }
        cfg.Sanitize()
        return cfg
    }

    ReadFields(doc) {
        for key, prop in Config.NumericFields {
            if !doc.Has(key)
                continue
            v := doc[key]
            if !IsNumber(v) || Type(v) = "String"
                throw Error(key " precisa ser um número")
            this.%prop% := v
        }
        if doc.Has("ahk_caminhos") {
            list := doc["ahk_caminhos"]
            if (Type(list) != "Array")
                throw Error("ahk_caminhos precisa ser uma lista")
            paths := []
            for p in list {
                if (Type(p) != "String")
                    throw Error("ahk_caminhos precisa conter textos")
                paths.Push(p)
            }
            this.AhkPaths := paths
        }
    }

    Sanitize() {
        d := Config(this.Root)
        if (this.Port <= 0 || this.Port > 65535)
            this.Port := d.Port
        if (this.DiscoveryIntervalSec < 5)
            this.DiscoveryIntervalSec := d.DiscoveryIntervalSec
        if (this.DefaultTimeoutSec < 0) ; 0 = sem limite
            this.DefaultTimeoutSec := d.DefaultTimeoutSec
        if (this.HeartbeatToleranceSec <= 0)
            this.HeartbeatToleranceSec := d.HeartbeatToleranceSec
        if (this.DoneGraceSec < 0)
            this.DoneGraceSec := d.DoneGraceSec
        if (this.DefaultMinutesSaved < 0)
            this.DefaultMinutesSaved := d.DefaultMinutesSaved
        if (this.HourlyCost < 0)
            this.HourlyCost := 0
        this.DetailRetentionHours := this.Clamp(this.DetailRetentionHours, 1, Config.MaxDetailHours, "retencao_detalhes_horas")
        this.AggregateRetentionDays := this.Clamp(this.AggregateRetentionDays, 1, Config.MaxAggregateDays, "retencao_resumo_dias")
        this.InboxRetentionDays := this.Clamp(this.InboxRetentionDays, 1, Config.MaxInboxDays, "retencao_inbox_dias")
    }

    ; Limites de privacidade: detalhes ate 24 h, resumo e entrada ate 7 dias. Fora da faixa, ajusta e avisa.
    Clamp(value, low, high, field) {
        if (value >= low && value <= high)
            return value
        fixed := Min(Max(value, low), high)
        note := field " fora da faixa permitida (" low " a " high "); ajustado para " fixed "."
        this.Warning := this.Warning != "" ? this.Warning " " note : note
        return fixed
    }

    DetailRetentionSec => this.DetailRetentionHours * 3600
    InboxRetentionSec => this.InboxRetentionDays * 86400

    ; Grava a configuracao editavel (usado pela tela de Configuracoes).
    Save() {
        doc := Map()
        for key, prop in Config.NumericFields
            doc[key] := this.%prop%
        doc["ahk_caminhos"] := this.AhkPaths
        Fs.WriteAtomic(this.ConfigDir "\" Config.FileName, JSON.stringify(doc))
    }
}
