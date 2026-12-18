; ============================================================================
; orchestrator_sdk.ahk - SDK dos bots para o Orquestrador (AutoHotkey v2)
;
; COMO USAR
;   No topo do seu bot.ahk:
;       #Requires AutoHotkey v2.0
;       #Include "..\_sdk\orchestrator_sdk.ahk"    ; ajuste o caminho relativo
;
;   Exemplo minimo:
;       OrchInfo("Iniciando")
;       for caminho in OrchInputFiles("*.csv") {
;           ; ... processa o arquivo ...
;           OrchItems(1)
;           OrchMarkDone(caminho)
;       }
;       OrchDone(true, "Concluido")
;
; PRIVACIDADE (IMPORTANTE)
;   Bots NAO devem imprimir dados pessoais (CPF, nome, telefone, e-mail,
;   chave PIX, valores de clientes). Logue apenas contagens e status.
;   O orquestrador tambem mascara padroes conhecidos e apaga os logs em 24h,
;   mas a primeira linha de defesa e o proprio bot.
;
; FORA DO ORQUESTRADOR
;   Se as variaveis ORCHESTRATOR_* nao existirem, as pastas de arquivos usam
;   subpastas ao lado do script (inbox, outbox, done, error) e o bot funciona
;   normalmente - as linhas ORCH_* apenas aparecem no console.
; ============================================================================

; ---------------------------------------------------------------- protocolo

; Todas as saidas vao para o stdout em UTF-8 (sem BOM).
OrchEmit(line) {
    if (OrchPanelState.Sink != "") {   ; testes: captura em vez do stdout
        (OrchPanelState.Sink)(line)
        return
    }
    FileAppend(line . "`n", "*", "UTF-8-RAW")
}

OrchHeartbeat(status := "alive") {
    OrchEmit("ORCH_HEARTBEAT " . JsonDump(Map("status", status)))
}

OrchLog(level, message) {
    level := StrUpper(String(level))
    switch level, true {  ; mesmos niveis que o host aceita (protocol.ahk)
        case "DEBUG", "INFO", "WARN", "WARNING", "ERROR":
        default: level := "INFO"
    }
    OrchEmit("ORCH_LOG " . level . " " . OrchOneLine(message))
}

OrchInfo(message) {
    OrchLog("INFO", message)
}

OrchWarn(message) {
    OrchLog("WARN", message)
}

OrchError(message) {
    OrchLog("ERROR", message)
}

; Guarda um valor associado a uma chave no estado do bot. O valor e gravado
; como TEXTO (string JSON): numeros e outros tipos viram String(value).
; O orquestrador mascara dados pessoais e limita o valor a 4 KB - nao guarde
; dados de clientes aqui, apenas contadores e marcadores (ex.: ultimo lote).
OrchStateSet(key, value) {
    OrchEmit("ORCH_STATE_SET " . JsonDump(Map("key", key, "value", String(value))))
}

; Informa n itens processados com sucesso (base do ganho real medido).
; n precisa ser um inteiro maior que zero; qualquer outro valor e ignorado.
OrchItems(n := 1) {
    count := OrchCount(n)
    if (count > 0)
        OrchEmit("ORCH_ITEMS " . count)
}

; Informa n itens que falharam (mesmas regras de OrchItems).
OrchItemsFailed(n := 1) {
    count := OrchCount(n)
    if (count > 0)
        OrchEmit("ORCH_ITEMS_FAILED " . count)
}

; Avisa que terminou. Bots de janela que nao fecham sozinhos DEVEM chamar isto.
OrchDone(ok := true, msg := "") {
    OrchPanelState.DoneSent := true
    line := "ORCH_DONE " . (ok ? "success" : "failed")
    if (msg != "")
        line .= " " . OrchOneLine(msg)
    OrchEmit(line)
}

; Devolve n como inteiro, ou 0 quando n nao e um inteiro valido ou e negativo
; (valores invalidos sao ignorados, nunca convertidos em 1).
OrchCount(n) {
    if !IsInteger(n) || n < 0
        return 0
    return Integer(n)
}

OrchOneLine(text) {
    return RegExReplace(String(text), "[\x00-\x1F]", " ")
}

; ---------------------------------------------------------------- pastas

OrchInputDir() {
    return OrchDirFromEnv("ORCHESTRATOR_INPUT_DIR", "inbox")
}

OrchOutputDir() {
    return OrchDirFromEnv("ORCHESTRATOR_OUTPUT_DIR", "outbox")
}

OrchDoneDir() {
    return OrchDirFromEnv("ORCHESTRATOR_DONE_DIR", "done")
}

OrchErrorDir() {
    return OrchDirFromEnv("ORCHESTRATOR_ERROR_DIR", "error")
}

OrchDirFromEnv(envName, fallbackSub) {
    dir := Trim(EnvGet(envName))
    if (dir = "")
        dir := A_ScriptDir . "\" . fallbackSub
    dir := RTrim(dir, "\")
    DirCreate(dir)   ; nao falha se a pasta ja existe
    return dir
}

; ---------------------------------------------------------------- arquivos

; Lista os caminhos completos dos arquivos da inbox (ignora temporarios).
OrchInputFiles(pattern := "*.*") {
    files := []
    Loop Files, OrchInputDir() . "\" . pattern, "F" {
        if (SubStr(A_LoopFileName, 1, 8) = ".parcial")
            continue
        files.Push(A_LoopFileFullPath)
    }
    return files
}

; Grava text em outbox\name de forma atomica: escreve em .parcial-* na mesma
; pasta e depois renomeia. NAO sobrescreve: se o nome ja existir, usa o sufixo
; _1, _2... (resumo.txt -> resumo_1.txt). Retorna o caminho final.
; encoding: "UTF-8" grava COM BOM (o Excel abre CSV acentuado direito);
; use "UTF-8-RAW" para UTF-8 sem BOM, ou "CP1252" etc. se quem le exigir.
OrchWriteOutput(name, text, encoding := "UTF-8") {
    SplitPath(name, &baseName)
    if (baseName = "")
        throw ValueError("Nome de saida invalido", -1)
    dir := OrchOutputDir()
    final := OrchUniquePath(dir, baseName)
    temp := dir . "\.parcial-" . A_TickCount . "-" . baseName
    try {
        FileAppend(text, temp, encoding)
        FileMove(temp, final, 0)
    } catch as err {
        try FileDelete(temp)
        throw err
    }
    return final
}

; Move o arquivo para a pasta done\ sem sobrescrever (sufixo _1, _2...).
OrchMarkDone(path) {
    return OrchMoveTo(path, OrchDoneDir())
}

; Move o arquivo para a pasta error\ sem sobrescrever (sufixo _1, _2...).
OrchMarkError(path) {
    return OrchMoveTo(path, OrchErrorDir())
}

OrchMoveTo(path, destDir) {
    SplitPath(path, &baseName)
    DirCreate(destDir)
    final := OrchUniquePath(destDir, baseName)
    FileMove(path, final, 0)
    return final
}

; Caminho livre em dir para baseName: se ja existe, acrescenta _1, _2... antes
; da extensao.
OrchUniquePath(dir, baseName) {
    final := dir . "\" . baseName
    if !FileExist(final)
        return final
    SplitPath(baseName, , , &ext, &stem)
    suffix := (ext = "") ? "" : "." . ext
    n := 1
    while FileExist(dir . "\" . stem . "_" . n . suffix)
        n++
    return dir . "\" . stem . "_" . n . suffix
}

; ---------------------------------------------------------------- JSON

; Serializa Map, Array, numeros e textos em JSON valido (com escape).
JsonDump(value) {
    if (value is OrchJsonRaw)
        return value.Text
    if (value is Map) {
        out := ""
        for k, v in value
            out .= (out = "" ? "" : ",") . JsonQuote(String(k)) . ":" . JsonDump(v)
        return "{" . out . "}"
    }
    if (value is Array) {
        out := ""
        for v in value
            out .= (out = "" ? "" : ",") . JsonDump(v)
        return "[" . out . "]"
    }
    if (value is Number)
        return String(value)
    return JsonQuote(String(value))
}

; Escapa aspas, barra invertida e TODOS os controles abaixo de 0x20
; (os sem atalho viram \u00XX), como exige o JSON.
JsonQuote(text) {
    out := ""
    Loop Parse, text {
        code := Ord(A_LoopField)
        switch code {
            case 34: out .= '\"'
            case 92: out .= "\\"
            case 8: out .= "\b"
            case 9: out .= "\t"
            case 10: out .= "\n"
            case 12: out .= "\f"
            case 13: out .= "\r"
            default: out .= (code < 32) ? Format("\u{:04X}", code) : A_LoopField
        }
    }
    return '"' . out . '"'
}

; Trecho JSON ja pronto (ex.: true/false literais), inserido como esta por JsonDump.
class OrchJsonRaw {
    __New(text) {
        this.Text := text
    }
}

; ---------------------------------------------------------------- protocolo 2
; Leitor de JSON, painel (stdin, ORCH_UI, ORCH_RESULT, ORCH_PROMPT) e ACK.
; Bots de protocolo 1 podem ignorar: nada daqui roda sem OrchPanelStart().
#Include "%A_LineFile%\..\orch_json.ahk"
#Include "%A_LineFile%\..\orchestrator_panel.ahk"
