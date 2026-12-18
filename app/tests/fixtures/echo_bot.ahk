#Requires AutoHotkey v2.0
; Bot de teste (protocolo 2): le comandos do stdin, grava cada linha em received.txt e responde ORCH_ACK
; com o eco. "shutdown" grava shutdown.txt e sai. Variante: ACK=0 nao responde; IGNORE=1 ignora shutdown.
; O teste le os arquivos enquanto o bot grava: repete se houver conflito de acesso.
Append(path, text) {
    loop 100 {
        try {
            FileAppend(text, path, "UTF-8-RAW")
            return
        }
        Sleep(20)
    }
}
Out(s) => FileAppend(s "`n", "*", "UTF-8-RAW")
stdin := FileOpen("*", "r")
Out('ORCH_UI {"op":"status","state":"idle"}')
if (EnvGet("TEST_SLOW") != "")
    Sleep(Integer(EnvGet("TEST_SLOW")))
while true {
    line := stdin.ReadLine()
    if (line = "" && stdin.AtEOF)
        break
    Append(A_ScriptDir "\received.txt", line "`n")
    if !RegExMatch(line, '"id":(\d+)', &m)
        continue
    if InStr(line, '"cmd":"shutdown"') {
        Append(A_ScriptDir "\shutdown.txt", "x")
        if (EnvGet("TEST_IGNORE") = "")
            break
        continue
    }
    if (EnvGet("TEST_NOACK") != "")
        continue
    esc := StrReplace(StrReplace(line, "\", "\\"), '"', '\"')
    Out('ORCH_ACK {"id":' m[1] ',"ok":' (InStr(line, "recusar") ? "false,`"error`":`"nao`"" : "true") ',"data":{"echo":"' esc '"}}')
}
