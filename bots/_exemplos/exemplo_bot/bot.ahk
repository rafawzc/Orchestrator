#Requires AutoHotkey v2.0
#Include "..\..\_sdk\orchestrator_sdk.ahk"
; Ao copiar para bots\exemplo_bot, o caminho do Include passa a ser "..\_sdk\...".
; Ajuste a linha acima conforme a profundidade da pasta.

OrchInfo("Exemplo iniciado")

for caminho in OrchInputFiles("*.txt") {
    OrchHeartbeat()
    try {
        conteudo := FileRead(caminho, "UTF-8")
        linhas := StrSplit(Trim(conteudo, "`r`n"), "`n").Length
        SplitPath(caminho, , , , &nomeSemExt)
        OrchWriteOutput(nomeSemExt . "_resumo.txt", "linhas: " . linhas . "`n")
        OrchMarkDone(caminho)
        OrchItems(1)
    } catch as erro {
        ; Nunca logue o conteudo do arquivo (pode ter dados pessoais).
        OrchError("Falha ao processar arquivo: " . erro.Message)
        OrchMarkError(caminho)
        OrchItemsFailed(1)
    }
}

OrchDone(true, "Exemplo concluido")
