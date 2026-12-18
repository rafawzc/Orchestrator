#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\redact.ahk"

; Diagnostico tecnico: um arquivo por dia (data\orchestrator-AAAAMMDD.log), maximo de 1 MB cada,
; cada linha mascarada e arquivos com mais de 24 h apagados.
class AppLog {
    static MaxBytes := 1048576
    static MaxAgeSec := 86400

    static Path(dir, epoch) => dir "\orchestrator-" StrReplace(Tempo.DayKey(epoch), "-", "") ".log"

    static Append(dir, text, epoch) {
        path := AppLog.Path(dir, epoch)
        try {
            Fs.EnsureDir(dir)
            if (FileExist(path) && FileGetSize(path) > AppLog.MaxBytes)
                FileDelete(path)
            FileAppend(Tempo.Iso(epoch) " " Redact.Text(text) "`n", path, "UTF-8-RAW")
        }
    }

    ; Apaga logs com mais de 24 h (pela data da ultima gravacao) e o orchestrator.log antigo.
    ; Devolve quantos apagou.
    static Prune(dir, now) {
        removed := 0
        for pattern in ["orchestrator-*.log", "orchestrator.log"] {
            loop files dir "\" pattern, "F" {
                if (now - Tempo.FileEpoch(A_LoopFilePath) <= AppLog.MaxAgeSec && A_LoopFileName != "orchestrator.log")
                    continue
                try {
                    FileDelete(A_LoopFilePath)
                    removed += 1
                }
            }
        }
        return removed
    }
}
