#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Atualizacao automatica pelas releases do GitHub (docs\ATUALIZACAO.md).
; Aqui fica a parte testavel: versoes, manifesto, hash e troca de arquivos com volta atras.
; Rede e janelas ficam em app\atualizar.ahk.

class Updater {
    static ManifestUrl := "https://github.com/rafawzc/Orchestrator/releases/latest/download/latest.json"
    static DownloadBase := "https://github.com/rafawzc/Orchestrator/releases/download/"
    static VersionRe := "D)^\d{1,4}\.\d{1,4}\.\d{1,4}$"   ; D): "$" nao aceita quebra de linha no fim
    static MaxNotes := 600
    static MaxFiles := 20000
    static MaxBytes := 200 * 1024 * 1024

    ; Trocados inteiros pela versao nova (pastas e arquivos que vem da release).
    static ReplaceDirs := ["app", "bots\_sdk", "bots\_exemplos"]
    static ReplaceFiles := ["VERSION", "Abrir Orchestrator.vbs", "Encerrar Orchestrator.vbs", "bots\LEIA-ME.txt", "tools\ahk\LEIA-ME.txt"]
    ; So criados se faltarem: os ajustes locais da pessoa nunca sao sobrescritos.
    static KeepFiles := ["config\chains.json", "config\orchestrator.json"]
    ; Sem estes o pacote baixado nao e um Orchestrator valido.
    static Required := ["VERSION", "app\Orchestrator.ahk", "app\atualizar.ahk"]

    ; Pasta de desenvolvimento (clone do git) nunca se atualiza sozinha.
    static ShouldCheck(root) => !DirExist(root "\.git")

    ; Versao instalada (arquivo VERSION na raiz) ou "" se faltar ou for invalida.
    static LocalVersion(root) {
        v := Str.Trim(Fs.ReadText(root "\VERSION"))
        return RegExMatch(v, Updater.VersionRe) ? v : ""
    }

    ; -1, 0 ou 1, comparando numero a numero (1.10.0 > 1.9.0).
    static Compare(a, b) {
        pa := StrSplit(a, "."), pb := StrSplit(b, ".")
        loop 3 {
            x := Integer(pa[A_Index]), y := Integer(pb[A_Index])
            if (x != y)
                return x > y ? 1 : -1
        }
        return 0
    }

    ; Sem VERSION (copia antiga) conta como mais velha que qualquer release.
    static IsNewer(remote, installed) => installed = "" || Updater.Compare(remote, installed) > 0

    ; Valida o latest.json da release. A URL do zip e montada aqui, nunca lida do arquivo.
    static ParseManifest(text) {
        m := Jsn.Load(text)
        if (Type(m) != "Map")
            throw Error("manifesto inválido")
        ver := Updater.Field(m, "versao")
        if !RegExMatch(ver, Updater.VersionRe)
            throw Error("versão inválida no manifesto")
        zip := Updater.Field(m, "zip")
        if (zip != "Orchestrator-" ver ".zip")
            throw Error("nome do pacote inválido no manifesto")
        sha := StrLower(Updater.Field(m, "sha256"))
        if !RegExMatch(sha, "D)^[0-9a-f]{64}$")
            throw Error("hash inválido no manifesto")
        files := m.Has("arquivos") ? m["arquivos"] : ""
        if (Type(files) != "Integer" || files < 1 || files > Updater.MaxFiles)
            throw Error("quantidade de arquivos inválida no manifesto")
        bytes := m.Has("bytes") ? m["bytes"] : ""
        if (Type(bytes) != "Integer" || bytes < 1 || bytes > Updater.MaxBytes)
            throw Error("tamanho inválido no manifesto")
        notes := (m.Has("notas") && Type(m["notas"]) = "String") ? m["notas"] : ""
        notes := Str.Truncate(Str.Trim(RegExReplace(notes, "[\x00-\x09\x0B\x0C\x0E-\x1F]")), Updater.MaxNotes)
        return { version: ver, zip: zip, sha256: sha, files: files, bytes: bytes, notes: notes,
            url: Updater.DownloadBase "v" ver "/" zip }
    }

    static Field(m, key) {
        if (!m.Has(key) || Type(m[key]) != "String")
            throw Error("campo " key " ausente no manifesto")
        return m[key]
    }

    ; SHA-256 do arquivo, em hexadecimal minusculo (CNG do Windows, sem programa externo).
    static Sha256File(path) {
        data := FileRead(path, "RAW")
        hAlg := 0, hHash := 0
        if DllCall("bcrypt\BCryptOpenAlgorithmProvider", "Ptr*", &hAlg, "WStr", "SHA256", "Ptr", 0, "UInt", 0, "UInt")
            throw Error("SHA-256 indisponível")
        out := Buffer(32)
        try {
            if DllCall("bcrypt\BCryptCreateHash", "Ptr", hAlg, "Ptr*", &hHash, "Ptr", 0, "UInt", 0, "Ptr", 0, "UInt", 0, "UInt", 0, "UInt")
                throw Error("SHA-256: falha ao iniciar")
            if DllCall("bcrypt\BCryptHashData", "Ptr", hHash, "Ptr", data, "UInt", data.Size, "UInt", 0, "UInt")
                throw Error("SHA-256: falha ao ler")
            if DllCall("bcrypt\BCryptFinishHash", "Ptr", hHash, "Ptr", out, "UInt", 32, "UInt", 0, "UInt")
                throw Error("SHA-256: falha ao concluir")
        } finally {
            if hHash
                DllCall("bcrypt\BCryptDestroyHash", "Ptr", hHash)
            DllCall("bcrypt\BCryptCloseAlgorithmProvider", "Ptr", hAlg, "UInt", 0)
        }
        hex := ""
        loop 32
            hex .= Format("{:02x}", NumGet(out, A_Index - 1, "UChar"))
        return hex
    }

    static CountFiles(dir) {
        n := 0
        loop files dir "\*", "FR"
            n += 1
        return n
    }

    ; Soma dos tamanhos: pega arquivo extraido pela metade (a contagem sozinha nao pega).
    static TotalBytes(dir) {
        n := 0
        loop files dir "\*", "FR"
            n += A_LoopFileSize
        return n
    }

    ; Verdadeiro quando a pasta tem exatamente os arquivos e bytes do manifesto.
    static StagingComplete(dir, manifest) => Updater.CountFiles(dir) = manifest.files && Updater.TotalBytes(dir) = manifest.bytes

    ; "" se o pacote extraido esta completo e e da versao esperada; senao o motivo.
    static CheckStaging(staging, manifest) {
        for rel in Updater.Required {
            if !Fs.IsFile(staging "\" rel)
                return "pacote incompleto (falta " rel ")"
        }
        if (Str.Trim(Fs.ReadText(staging "\VERSION")) != manifest.version)
            return "pacote de outra versão"
        if !Updater.StagingComplete(staging, manifest)
            return "pacote incompleto (arquivos faltando ou pela metade)"
        return ""
    }

    ; Troca os itens da release em root. O que existia vai para backup; qualquer falha desfaz tudo.
    ; Se nem a volta atras der certo, o erro lancado tem Extra = "rollback-incompleto".
    static Apply(root, staging, backup) {
        DirCreate(backup)
        done := []
        try {
            for rel in Updater.ReplaceDirs
                Updater.Swap(root, staging, backup, rel, true, done)
            for rel in Updater.ReplaceFiles
                Updater.Swap(root, staging, backup, rel, false, done)
            for rel in Updater.KeepFiles {
                if (FileExist(root "\" rel) || !Fs.IsFile(staging "\" rel))
                    continue
                Updater.EnsureParent(root "\" rel)
                done.Push({ rel: rel, dir: false, hadOld: false })
                FileCopy(staging "\" rel, root "\" rel)
            }
        } catch as e {
            if !Updater.Rollback(root, backup, done)
                throw Error(e.Message, -1, "rollback-incompleto")
            throw e
        }
    }

    static Swap(root, staging, backup, rel, isDir, done) {
        src := staging "\" rel
        if !(isDir ? DirExist(src) : Fs.IsFile(src))
            return
        dst := root "\" rel
        hadOld := FileExist(dst) != ""
        if hadOld {
            Updater.EnsureParent(backup "\" rel)
            Updater.MoveItem(dst, backup "\" rel, isDir)
        }
        done.Push({ rel: rel, dir: isDir, hadOld: hadOld })
        Updater.EnsureParent(dst)
        if isDir
            DirCopy(src, dst)
        else
            FileCopy(src, dst)
    }

    ; Desfaz na ordem inversa: apaga o que entrou e devolve o que estava antes.
    ; Continua mesmo se um passo falhar; devolve false se algo nao voltou.
    static Rollback(root, backup, done) {
        ok := true
        i := done.Length
        while (i >= 1) {
            step := done[i--]
            dst := root "\" step.rel
            try {
                Updater.DeleteItem(dst, step.dir)
                if step.hadOld
                    Updater.MoveItem(backup "\" step.rel, dst, step.dir)
            } catch {
                ok := false
            }
        }
        return ok
    }

    static MoveItem(from, to, isDir) {
        if isDir
            DirMove(from, to)
        else
            FileMove(from, to)
    }

    static DeleteItem(path, isDir) {
        if !FileExist(path)
            return
        if isDir
            DirDelete(path, true)
        else
            FileDelete(path)
    }

    static EnsureParent(path) {
        SplitPath(path, , &dir)
        if (dir != "" && !DirExist(dir))
            DirCreate(dir)
    }
}
