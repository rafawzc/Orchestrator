#Requires AutoHotkey v2.0
#Include "..\..\_sdk\orchestrator_sdk.ahk"
; Exemplo de bot de painel (protocolo 2). TODOS os dados abaixo sao inventados.
; Mostra: acoes (iniciar/pausar/continuar/parar/limpar), tabela ao vivo,
; estatisticas, progresso, log, uma confirmacao, resultado e uso de configuracao.
; Ao copiar para bots\exemplo_painel, o caminho do Include vira "..\_sdk\...".

class Exemplo {
    static Rodando := false
    static Pausado := false
    static Cancelar := false
    static Execucoes := 0
    static Nomes := ["Ana Exemplo", "Bruno Teste", "Carla Ficticia", "Diego Demo", "Eva Modelo", "Fabio Amostra"]
}

OrchOnConfig(ValidaConfig)
OrchOnAction("iniciar", Iniciar)
OrchOnAction("pausar", Pausar)
OrchOnAction("continuar", Continuar)
OrchOnAction("parar", Parar)
OrchOnAction("limpar", Limpar)
OrchPanelStart()
OrchUiSet("dica", "Escolha a quantidade de lotes e clique em Iniciar.")

; Regras entre campos ficam no bot: recusar aqui vira erro 422 na tela.
ValidaConfig(valores) {
    atraso := valores.Get("atraso_ms", 300)
    if (!IsInteger(atraso) || atraso < 50 || atraso > 5000)
        throw Error("O atraso precisa estar entre 50 e 5000 ms.")
}

Iniciar(args) {
    if Exemplo.Rodando
        throw Error("O lote ja esta rodando.")
    lotes := args.Get("lotes", 1)
    if (!IsInteger(lotes) || lotes < 1 || lotes > 5)
        throw Error("Quantidade de lotes invalida.")
    Exemplo.Rodando := true
    Exemplo.Pausado := false
    Exemplo.Cancelar := false
    OrchDefer(ExecutaLotes.Bind(Integer(lotes)))   ; trabalho longo: retorna o ACK agora
    return ""
}

Pausar(args) {
    Exemplo.Pausado := true
    OrchUiStatus("paused", "Pausado pelo operador")
    return ""
}

Continuar(args) {
    Exemplo.Pausado := false
    OrchUiStatus("running", "Retomando")
    return ""
}

Parar(args) {
    Exemplo.Cancelar := true
    Exemplo.Pausado := false
    return ""
}

Limpar(args) {
    OrchUiClear("fila")
    OrchUiSet(Map("total", 0, "processados", 0, "falhas", 0, "progresso", Map("current", 0, "total", 0)))
    return ""
}

ExecutaLotes(lotes) {
    try {
        Rodar(lotes)
    } finally {
        Exemplo.Rodando := false
    }
}

Rodar(lotes) {
    cfg := OrchConfig()
    atraso := cfg.Get("atraso_ms", 300)
    prefixo := cfg.Get("prefixo", "EX")
    falharACada := cfg.Get("falhar_a_cada", 7)
    itensPorLote := 5
    total := lotes * itensPorLote

    pergunta := Format("Foram gerados {} itens de exemplo em {} lote(s). Iniciar o processamento?", total, lotes)
    if !OrchConfirm("Confirmar execucao", pergunta, 120000, "Iniciar", "Cancelar") {
        OrchUiStatus("idle", "Execucao cancelada antes de comecar")
        return
    }

    Exemplo.Execucoes += 1
    OrchUiClear("fila")
    OrchUiSet(Map("total", total, "processados", 0, "falhas", 0, "progresso", Map("current", 0, "total", total, "label", "Lote 1")))
    OrchUiSet("dica", "Pause, continue ou pare a qualquer momento.")
    OrchUiLog("info", "Iniciando " . total . " itens em " . lotes . " lote(s).")
    OrchInfo("Execucao de exemplo iniciada")

    resultado := []
    feitos := 0
    falhas := 0
    Loop lotes {
        lote := A_Index
        OrchUiLog("info", "Lote " . lote . " de " . lotes)
        Loop itensPorLote {
            if !EsperaVez(atraso) {
                Encerra("Execucao interrompida", feitos, falhas, total, resultado)
                return
            }
            n := (lote - 1) * itensPorLote + A_Index
            codigo := Format("{}-{:04}", prefixo, n)
            nome := Exemplo.Nomes[Mod(n - 1, Exemplo.Nomes.Length) + 1]
            valor := 100 + n * 12.5
            falhou := (falharACada > 0 && Mod(n, falharACada) = 0)
            status := falhou ? "falha" : "ok"
            OrchUiStatus("running", "Processando lote " . lote, codigo)
            OrchUiRows("fila", [Map("codigo", codigo, "nome", nome, "valor", valor, "status", status)])
            if falhou {
                falhas += 1
                OrchItemsFailed(1)
                OrchUiLog("warn", codigo . " falhou (simulado)")
            } else {
                feitos += 1
                OrchItems(1)
            }
            resultado.Push([codigo, nome, valor, status])
            OrchUiSet(Map("processados", feitos, "falhas", falhas, "progresso", Map("current", feitos + falhas, "total", total, "label", "Lote " . lote)))
        }
    }
    Encerra("Concluido", feitos, falhas, total, resultado)
}

; Espera o atraso do item, respeitando pausa e cancelamento. false = parar.
EsperaVez(atraso) {
    Sleep(atraso)
    ; Pausa e cancelamento sao conferidos DEPOIS do atraso: uma pausa pedida durante o Sleep vale antes
    ; de o proximo item emitir "running" (senao a tela voltaria a Rodando com o bot parado).
    while Exemplo.Pausado && !Exemplo.Cancelar
        Sleep(100)
    return !Exemplo.Cancelar
}

Encerra(mensagem, feitos, falhas, total, resultado) {
    colunas := [Map("id", "codigo", "label", "Codigo"), Map("id", "nome", "label", "Nome"), Map("id", "valor", "label", "Valor"), Map("id", "status", "label", "Status")]
    resumo := Format("{} ok, {} falhas de {} itens", feitos, falhas, total)
    OrchResult("exec-" . Exemplo.Execucoes, "Execucao " . Exemplo.Execucoes, colunas, resultado, resumo, "status")
    OrchUiStatus("done", mensagem)
    OrchUiLog("success", mensagem . ": " . resumo)
    OrchInfo(mensagem . " (" . feitos . " ok, " . falhas . " falhas)")
}
