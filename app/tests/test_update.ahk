#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\update.ahk"

Test("update: comparação de versões", UpdateCompare)
Test("update: versão local lida do VERSION", UpdateLocalVersion)
Test("update: manifesto válido e URL montada pelo app", UpdateManifestOk)
Test("update: manifesto inválido é recusado", UpdateManifestBad)
Test("update: SHA-256 de arquivo", UpdateSha256)
Test("update: pacote extraído é conferido", UpdateCheckStaging)
Test("update: aplica, preserva dados/bots/config e guarda backup", UpdateApply)
Test("update: falha no meio desfaz tudo", UpdateApplyRollback)
Test("update: clone do git não se atualiza", UpdateShouldCheck)
Test("update: volta atrás informa quando não conseguiu restaurar", UpdateRollbackReport)

UpdateCompare() {
    AssertEq(Updater.Compare("1.2.3", "1.2.3"), 0)
    AssertEq(Updater.Compare("1.10.0", "1.9.9"), 1)
    AssertEq(Updater.Compare("2.0.0", "10.0.0"), -1)
    AssertEq(Updater.Compare("3.0.1", "3.0.0"), 1)
    AssertTrue(Updater.IsNewer("1.0.0", ""), "sem VERSION local")
    AssertTrue(Updater.IsNewer("3.1.0", "3.0.9"))
    AssertFalse(Updater.IsNewer("3.0.0", "3.0.0"))
    AssertFalse(Updater.IsNewer("2.9.9", "3.0.0"), "nunca volta versão")
}

UpdateLocalVersion() {
    root := TempDir("upd_ver")
    AssertEq(Updater.LocalVersion(root), "")
    WriteText(root "\VERSION", "3.1.0`r`n")
    AssertEq(Updater.LocalVersion(root), "3.1.0")
    WriteText(root "\VERSION", "3.1.0-beta")
    AssertEq(Updater.LocalVersion(root), "")
}

ManifestText(over := "") {
    m := Map("versao", "3.1.0", "zip", "Orchestrator-3.1.0.zip", "sha256", StrRepeat("ab", 32), "arquivos", 120, "bytes", 5000, "notas", "Novidade`n- item")
    if IsObject(over) {
        for k, v in over {
            if (v = "__del")
                m.Delete(k)
            else
                m[k] := v
        }
    }
    return Jsn.Dump(m)
}

StrRepeat(s, n) {
    out := ""
    loop n
        out .= s
    return out
}

UpdateManifestOk() {
    m := Updater.ParseManifest(ManifestText())
    AssertEq(m.version, "3.1.0")
    AssertEq(m.files, 120)
    AssertEq(m.url, "https://github.com/rafawzc/Orchestrator/releases/download/v3.1.0/Orchestrator-3.1.0.zip")
    AssertEq(m.notes, "Novidade`n- item")
    m := Updater.ParseManifest(ManifestText(Map("sha256", StrRepeat("AB", 32), "notas", "__del")))
    AssertEq(m.sha256, StrRepeat("ab", 32), "hash vira minúsculo")
    AssertEq(m.notes, "")
}

UpdateManifestBad() {
    bads := [Map("versao", "3.1"), Map("versao", "__del"), Map("versao", "3.1.0;x"),
        Map("zip", "Orchestrator-3.0.0.zip"), Map("zip", "..\..\x.zip"), Map("sha256", "abc"), Map("sha256", 5),
        Map("arquivos", 0), Map("arquivos", "10"), Map("arquivos", 999999),
        Map("bytes", "__del"), Map("bytes", 0), Map("bytes", 999999999999), Map("versao", "3.1.0`n")]
    for over in bads {
        ok := false
        try {
            Updater.ParseManifest(ManifestText(over))
            ok := true
        }
        AssertFalse(ok, "deveria recusar " Jsn.Dump(over))
    }
    for text in ["", "nao e json", "[1,2]", "{"] {
        ok := false
        try {
            Updater.ParseManifest(text)
            ok := true
        }
        AssertFalse(ok, "deveria recusar <" text ">")
    }
}

UpdateSha256() {
    dir := TempDir("upd_sha")
    WriteText(dir "\a.txt", "abc")
    AssertEq(Updater.Sha256File(dir "\a.txt"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    WriteText(dir "\vazio.txt", "")
    AssertEq(Updater.Sha256File(dir "\vazio.txt"), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
}

; Pacote de release falso com a versao dada.
MakeStaging(ver) {
    s := TempDir("upd_stage")
    WriteText(s "\VERSION", ver)
    WriteText(s "\app\Orchestrator.ahk", "novo " ver)
    WriteText(s "\app\atualizar.ahk", "upd " ver)
    WriteText(s "\app\web\index.html", "html " ver)
    WriteText(s "\Abrir Orchestrator.vbs", "vbs " ver)
    WriteText(s "\bots\_sdk\orchestrator_sdk.ahk", "sdk " ver)
    WriteText(s "\bots\LEIA-ME.txt", "leia " ver)
    WriteText(s "\config\chains.json", "{`"novo`":1}")
    WriteText(s "\config\orchestrator.json", "{`"porta`":1}")
    return s
}

MakeInstalled() {
    r := TempDir("upd_root")
    WriteText(r "\VERSION", "3.0.0")
    WriteText(r "\app\Orchestrator.ahk", "velho")
    WriteText(r "\app\arquivo_removido.ahk", "sai")
    WriteText(r "\Abrir Orchestrator.vbs", "vbs velho")
    WriteText(r "\bots\_sdk\orchestrator_sdk.ahk", "sdk velho")
    WriteText(r "\bots\bot_pix\bot.ahk", "bot real")
    WriteText(r "\config\chains.json", "{`"meu`":1}")
    WriteText(r "\data\stats.json", "{}")
    WriteText(r "\handoff\x\in.txt", "x")
    return r
}

UpdateCheckStaging() {
    s := MakeStaging("3.1.0")
    m := { version: "3.1.0", files: Updater.CountFiles(s), bytes: Updater.TotalBytes(s) }
    AssertEq(Updater.CheckStaging(s, m), "")
    AssertContains(Updater.CheckStaging(s, { version: "3.2.0", files: m.files, bytes: m.bytes }), "outra versão")
    AssertContains(Updater.CheckStaging(s, { version: "3.1.0", files: m.files + 1, bytes: m.bytes }), "incompleto")
    AssertContains(Updater.CheckStaging(s, { version: "3.1.0", files: m.files, bytes: m.bytes + 1 }), "pela metade")
    FileDelete(s "\app\atualizar.ahk")
    AssertContains(Updater.CheckStaging(s, m), "app\atualizar.ahk")
}

UpdateApply() {
    r := MakeInstalled()
    s := MakeStaging("3.1.0")
    b := r "\data\atualizacao\anterior"
    Updater.Apply(r, s, b)
    AssertEq(Updater.LocalVersion(r), "3.1.0")
    AssertEq(Fs.ReadText(r "\app\Orchestrator.ahk"), "novo 3.1.0")
    AssertEq(Fs.ReadText(r "\app\web\index.html"), "html 3.1.0")
    AssertFalse(FileExist(r "\app\arquivo_removido.ahk"), "app é trocado inteiro")
    AssertEq(Fs.ReadText(r "\Abrir Orchestrator.vbs"), "vbs 3.1.0")
    AssertEq(Fs.ReadText(r "\bots\_sdk\orchestrator_sdk.ahk"), "sdk 3.1.0")
    AssertEq(Fs.ReadText(r "\bots\LEIA-ME.txt"), "leia 3.1.0", "arquivo novo é criado")
    AssertEq(Fs.ReadText(r "\bots\bot_pix\bot.ahk"), "bot real", "bot real intacto")
    AssertEq(Fs.ReadText(r "\config\chains.json"), "{`"meu`":1}", "config local preservada")
    AssertEq(Fs.ReadText(r "\config\orchestrator.json"), "{`"porta`":1}", "config que faltava é criada")
    AssertEq(Fs.ReadText(r "\data\stats.json"), "{}")
    AssertEq(Fs.ReadText(r "\handoff\x\in.txt"), "x")
    AssertEq(Fs.ReadText(b "\app\Orchestrator.ahk"), "velho", "backup do app")
    AssertEq(Fs.ReadText(b "\VERSION"), "3.0.0", "backup do VERSION")
}

UpdateApplyRollback() {
    r := MakeInstalled()
    s := MakeStaging("3.1.0")
    b := r "\data\atualizacao\anterior"
    ; Um arquivo aberto sem compartilhamento impede mover o VBS: a troca falha no meio.
    lock := FileOpen(r "\Abrir Orchestrator.vbs", "r -rwd")
    failed := false
    try {
        Updater.Apply(r, s, b)
    } catch {
        failed := true
    }
    lock.Close()
    AssertTrue(failed, "deveria falhar")
    AssertEq(Updater.LocalVersion(r), "3.0.0", "VERSION volta")
    AssertEq(Fs.ReadText(r "\app\Orchestrator.ahk"), "velho", "app volta")
    AssertEq(Fs.ReadText(r "\app\arquivo_removido.ahk"), "sai")
    AssertEq(Fs.ReadText(r "\bots\_sdk\orchestrator_sdk.ahk"), "sdk velho", "sdk volta")
    AssertEq(Fs.ReadText(r "\Abrir Orchestrator.vbs"), "vbs velho")
    AssertFalse(FileExist(r "\config\orchestrator.json"), "nada novo fica")
}

UpdateShouldCheck() {
    r := TempDir("upd_git")
    AssertTrue(Updater.ShouldCheck(r))
    DirCreate(r "\.git")
    AssertFalse(Updater.ShouldCheck(r))
}

UpdateRollbackReport() {
    r := TempDir("upd_rb")
    b := r "\backup"
    WriteText(r "\app\novo.ahk", "novo")
    WriteText(b "\VERSION", "3.0.0")
    AssertTrue(Updater.Rollback(r, b, [{ rel: "VERSION", dir: false, hadOld: true }]), "restaura")
    AssertEq(Fs.ReadText(r "\VERSION"), "3.0.0")
    ; backup do app sumiu: a pasta nova sai, mas nada volta -> false
    AssertFalse(Updater.Rollback(r, b, [{ rel: "app", dir: true, hadOld: true }]), "avisa falha")
}
