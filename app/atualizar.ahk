#Requires AutoHotkey v2.0
#Warn All, StdOut
#SingleInstance Off
#NoTrayIcon
#Include "%A_LineFile%\..\lib\core\update.ahk"
; Atualizador: "Abrir Orchestrator.vbs" roda este script (e espera) antes de abrir o app.
; Confere a ultima release no GitHub; se houver versao nova, pergunta e atualiza.
; Sem internet, com o app aberto ou em qualquer erro, sai quieto: o app abre na versao atual.
; Detalhes: docs\ATUALIZACAO.md.

global UpdMutexName := "Local\OrchestratorAHK_v3"   ; o mesmo de Orchestrator.ahk
global UpdSelfMutex := "Local\OrchestratorAtualizador"
global UpdAskSeconds := 300   ; sem resposta = "nao" (o app abre na versao atual)
global UpdTitle := "Orchestrator"
global UpdMaxLogBytes := 65536

if (A_LineFile = A_ScriptFullPath) {   ; incluido por um teste, nao roda sozinho
    SetWorkingDir(A_Temp)   ; nunca segurar a pasta app: ela e trocada na atualizacao
    ExitApp(RunUpdater(RegExReplace(A_ScriptDir, "\\[^\\]+$")))
}

; Sempre devolve 0: o launcher abre o app de qualquer jeito.
RunUpdater(root) {
    try {
        UpdateMain(root)
    } catch as err {
        UpdLog(root, "erro inesperado: " err.Message)
    }
    return 0
}

UpdateMain(root) {
    if !Updater.ShouldCheck(root)
        return
    if OrchestratorRunning()
        return
    ; Um atualizador por vez (duplo clique repetido): o mutex vive ate o processo sair.
    DllCall("CreateMutexW", "Ptr", 0, "Int", 1, "WStr", UpdSelfMutex, "Ptr")
    if (A_LastError = 183)  ; ERROR_ALREADY_EXISTS
        return
    installed := Updater.LocalVersion(root)
    work := root "\data\atualizacao\tmp"
    if DirExist(work)
        DirDelete(work, true)   ; se nao der para limpar, aborta (cai no log)
    DirCreate(work)
    try {
        HttpSave(Updater.ManifestUrl, work "\latest.json", 5000)
        m := Updater.ParseManifest(Fs.ReadText(work "\latest.json"))
    } catch as e {
        UpdLog(root, "sem verificação: " e.Message)
        return
    }
    if !Updater.IsNewer(m.version, installed)
        return
    if !AskToUpdate(m, installed)
        return
    progress := ShowProgress("Baixando a versão " m.version "…")
    try {
        InstallRelease(root, m, work, progress)
    } catch as e {
        progress.Destroy()
        broken := e.Extra = "rollback-incompleto"
        UpdLog(root, "falha ao atualizar para " m.version ": " e.Message (broken ? " (volta atrás incompleta)" : ""))
        if broken
            MsgBox("A atualização falhou e não foi possível voltar a versão anterior por completo (" e.Message ").`n`n"
                "A cópia da versão anterior está em:`n" root "\data\atualizacao\anterior`n`nAvise o suporte.", UpdTitle, "Iconx 0x40000")
        else
            MsgBox("Não foi possível atualizar agora (" e.Message ").`n`nO Orchestrator vai abrir na versão atual; "
                "a atualização será oferecida de novo na próxima vez.", UpdTitle, "Icon! 0x40000")
        return
    }
    progress.Destroy()
    try DirDelete(work, true)
    UpdLog(root, "atualizado de " (installed = "" ? "(sem versão)" : installed) " para " m.version)
    MsgBox("Orchestrator atualizado para a versão " m.version ".", UpdTitle, "Iconi T4 0x40000")
}

InstallRelease(root, m, work, progress) {
    zip := work "\" m.zip
    HttpSave(m.url, zip, 120000)
    if (Updater.Sha256File(zip) != m.sha256)
        throw Error("o arquivo baixado não confere")
    progress["msg"].Value := "Instalando a versão " m.version "…"
    staging := work "\extraido"
    DirCreate(staging)
    ExtractZip(zip, staging, m)
    reason := Updater.CheckStaging(staging, m)
    if (reason != "")
        throw Error(reason)
    backup := root "\data\atualizacao\anterior"
    try DirDelete(backup, true)
    Updater.Apply(root, staging, backup)
}

OrchestratorRunning() {
    h := DllCall("OpenMutexW", "UInt", 0x100000, "Int", 0, "WStr", UpdMutexName, "Ptr")  ; SYNCHRONIZE
    if h
        DllCall("CloseHandle", "Ptr", h)
    return h != 0
}

AskToUpdate(m, installed) {
    msg := "Há uma versão nova do Orchestrator: " m.version
    msg .= installed != "" ? " (você está com a " installed ")." : "."
    if (m.notes != "")
        msg .= "`n`nNovidades:`n" m.notes
    msg .= "`n`nAtualizar agora? Leva poucos segundos.`nSeus bots, dados e configurações são mantidos."
    return MsgBox(msg, UpdTitle " — atualização disponível", "YesNo Iconi 0x40000 T" UpdAskSeconds) = "Yes"
}

ShowProgress(text) {
    g := Gui("+AlwaysOnTop -SysMenu +ToolWindow", UpdTitle)
    g.SetFont("s10", "Segoe UI")
    g.AddText("vmsg w320", text)
    bar := g.AddProgress("w320 h8 -Smooth 0x8")  ; PBS_MARQUEE
    SendMessage(0x40A, 1, 30, bar)  ; PBM_SETMARQUEE: barra animada enquanto baixa
    g.Show("AutoSize")
    return g
}

; GET com tempo limite, usando o proxy configurado no Windows (se houver). Grava o corpo em path.
HttpSave(url, path, receiveMs) {
    req := ComObject("WinHttp.WinHttpRequest.5.1")
    req.Open("GET", url, false)
    req.SetTimeouts(4000, 4000, 10000, receiveMs)
    proxy := SystemProxy()
    if (proxy != "")
        req.SetProxy(2, proxy)  ; HTTPREQUEST_PROXYSETTING_PROXY
    req.SetRequestHeader("User-Agent", "Orchestrator-atualizador")
    req.Send()
    if (req.Status != 200)
        throw Error("servidor respondeu " req.Status)
    size := req.GetResponseHeader("Content-Length")
    if (size != "" && IsInteger(size) && size + 0 > Updater.MaxBytes)
        throw Error("arquivo grande demais")
    stream := ComObject("ADODB.Stream")
    stream.Type := 1  ; binario
    stream.Open()
    stream.Write(req.ResponseBody)
    stream.SaveToFile(path, 2)  ; sobrescreve
    stream.Close()
}

SystemProxy() {
    key := "HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
    try {
        if RegRead(key, "ProxyEnable", 0)
            return RegRead(key, "ProxyServer", "")
    }
    return ""
}

; Extrai com o proprio Windows (sem programa externo) e espera todos os arquivos estarem
; completos (contagem e bytes do manifesto); se o tempo acabar, CheckStaging recusa o pacote.
ExtractZip(zip, dest, manifest) {
    shell := ComObject("Shell.Application")
    src := shell.NameSpace(zip)
    dst := shell.NameSpace(dest)
    if (!IsObject(src) || !IsObject(dst))
        throw Error("não foi possível abrir o pacote")
    dst.CopyHere(src.Items(), 4 | 16 | 512 | 1024)  ; sem janela, sim para tudo, sem confirmar pastas, sem erros na tela
    deadline := A_TickCount + 120000
    while (!Updater.StagingComplete(dest, manifest) && A_TickCount < deadline)
        Sleep(250)
}

UpdLog(root, text) {
    dir := root "\data\atualizacao"
    path := dir "\atualizacao.log"
    try {
        if !DirExist(dir)
            DirCreate(dir)
        if (FileExist(path) && FileGetSize(path) > UpdMaxLogBytes)
            FileDelete(path)
        FileAppend(FormatTime(, "yyyy-MM-dd HH:mm:ss") " " text "`n", path, "UTF-8")
    }
}
