#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\redact.ahk"
; Pastas de troca de arquivos entre bots: handoff\<bot>\{inbox,outbox,done,error}.
; A escrita e sempre atomica e nunca sobrescreve (porte de internal/handoff).

class Handoff {
    static Folders := ["inbox", "outbox", "done", "error"]
    static ReservedStems := Map("CON", 1, "PRN", 1, "AUX", 1, "NUL", 1)
    static ErrExists := "já existe um arquivo com esse nome"
    static ErrTooLarge := "arquivo grande demais"

    ; Devolve (e cria) as pastas de um bot: Map com inbox, outbox, done e error.
    static For(root, botId) {
        if !Handoff.ValidId(botId)
            throw ValueError("id de bot inválido: " botId)
        base := root "\" botId
        dirs := Map()
        for f in Handoff.Folders {
            dirs[f] := base "\" f
            Fs.EnsureDir(dirs[f])
        }
        return dirs
    }

    static ValidId(id) => id != "" && id != "." && id != ".." && !RegExMatch(id, '[/\\:*?"<>|]')

    ; Diz se um nome de arquivo pode ser aceito (sem caminhos nem caracteres estranhos).
    static SafeName(name) {
        if (Type(name) != "String" || !RegExMatch(name, "^[\p{L}\p{N} ._()\-]{1,120}\z"))
            return false
        if (SubStr(name, 1, 1) = "." || SubStr(name, -1) = "." || SubStr(name, -1) = " ")
            return false
        return !Handoff.Reserved(name)
    }

    ; CON, PRN, AUX, NUL, COM1-9 e LPT1-9, com ou sem extensao.
    static Reserved(name) {
        stem := StrUpper(RTrim(StrSplit(name, ".")[1], " "))
        if Handoff.ReservedStems.Has(stem)
            return true
        return RegExMatch(stem, "^(COM|LPT)[1-9]$")
    }

    ; Move src para dst sem sobrescrever. Devolve "" ou o motivo ("existe", "ausente", mensagem).
    static MoveNoClobber(src, dst) {
        if !FileExist(src)
            return "ausente"
        if FileExist(dst)
            return "existe"
        try FileMove(src, dst, 0)
        catch as e
            return FileExist(dst) ? "existe" : e.Message
        return ""
    }

    ; Grava buf (Buffer com size bytes) em dir\name passando por um arquivo temporario.
    ; Devolve "" ou "invalido", "grande", "existe" ou uma mensagem de erro.
    static WriteAtomic(dir, name, buf, size, maxBytes) {
        if !Handoff.SafeName(name)
            return "invalido"
        if (size > maxBytes)
            return "grande"
        tmp := dir "\.parcial-" Util.NewId("")
        try Fs.WriteBytesAtomic(tmp, buf, size)
        catch as e
            return e.Message
        r := Handoff.MoveNoClobber(tmp, dir "\" name)
        if (r != "")
            try FileDelete(tmp)
        return r
    }

    ; Lista as pastas de um bot (so nome/tamanho/data). Maps no formato da API.
    static Summarize(dirs, maxFiles) {
        out := []
        for f in Handoff.Folders {
            files := Handoff.List(dirs[f])
            sum := Map("folder", f, "count", files.Length)
            shown := []
            for entry in files {
                if (shown.Length >= maxFiles)
                    break
                shown.Push(entry)
            }
            sum["files"] := shown
            out.Push(sum)
        }
        return out
    }

    static List(dir) {
        items := []
        loop files dir "\*", "F" {
            if (SubStr(A_LoopFileName, 1, 1) = ".")
                continue
            modTime := Tempo.FileEpoch(A_LoopFilePath)
            items.Push(Map("name", A_LoopFileName, "display", Redact.Text(A_LoopFileName), "size", A_LoopFileSize, "mod_time", Tempo.Iso(modTime), "_t", modTime))
        }
        items := Util.Sorted(items, (a, b) => b["_t"] - a["_t"])
        for it in items
            it.Delete("_t")
        return items
    }

    ; Leva um arquivo de uma pasta do bot para outra. Devolve "" ou "existe"/"ausente"/"invalido"/mensagem.
    static Move(dirs, from, to, name) {
        if (!dirs.Has(from) || !dirs.Has(to) || !Handoff.SafeName(name))
            return "invalido"
        return Handoff.MoveNoClobber(dirs[from] "\" name, dirs[to] "\" name)
    }

    ; Apaga arquivos de outbox/done/error mais velhos que ttl e da inbox mais velhos que
    ; inboxTtl (<= 0 desliga), em todos os bots, alem de restos de gravacoes interrompidas.
    ; Tempos em segundos; now em epoch. Devolve quantos apagou.
    static Prune(root, ttl, inboxTtl, now) {
        removed := 0
        if !DirExist(root)
            return 0
        bots := []
        loop files root "\*", "D"
            bots.Push(A_LoopFilePath)
        for botDir in bots {
            for f in Handoff.Folders {
                files := []
                loop files botDir "\" f "\*", "F"
                    files.Push(A_LoopFilePath)
                for path in files {
                    SplitPath(path, &fileName)
                    age := now - Tempo.FileEpoch(path)
                    limit := f = "inbox" ? inboxTtl : ttl
                    partial := SubStr(fileName, 1, 9) = ".parcial-"
                    if ((limit > 0 && age > limit) || (partial && age > 3600)) {
                        try {
                            FileDelete(path)
                            removed += 1
                        }
                    }
                }
            }
        }
        return removed
    }
}
