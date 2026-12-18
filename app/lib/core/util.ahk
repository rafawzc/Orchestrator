#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\..\vendor\JSON.ahk"
; Utilitarios compartilhados: tempo (epoch em segundos UTC), JSON, arquivos, texto.

class Tempo {
    static Origin := "19700101000000"

    ; Segundos desde 1970 (UTC).
    static Epoch() => DateDiff(A_NowUTC, Tempo.Origin, "S")

    static Iso(epoch) {
        stamp := DateAdd(Tempo.Origin, epoch, "S")
        return FormatTime(stamp, "yyyy-MM-dd") "T" FormatTime(stamp, "HH:mm:ss") "Z"
    }

    ; Le "2026-12-18T10:30:00Z" (ou com deslocamento +-HH:MM). Devolve -1 se invalido.
    static FromIso(text) {
        if !RegExMatch(text, "^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|[+-]\d\d:\d\d)?", &m)
            return -1
        epoch := DateDiff(m[1] m[2] m[3] m[4] m[5] m[6], Tempo.Origin, "S")
        if (m.Count >= 7 && m[7] != "" && m[7] != "Z") {
            sign := SubStr(m[7], 1, 1) = "-" ? -1 : 1
            epoch -= sign * (SubStr(m[7], 2, 2) * 3600 + SubStr(m[7], 5, 2) * 60)
        }
        return epoch
    }

    ; Deslocamento do fuso local em segundos (arredondado a 15 min).
    static LocalOffset() => Round(DateDiff(A_Now, A_NowUTC, "S") / 900) * 900

    static LocalStamp(epoch) => DateAdd(Tempo.Origin, epoch + Tempo.LocalOffset(), "S")

    ; Chave do dia local ("2026-12-18"), deslocada por addDays dias.
    static DayKey(epoch, addDays := 0) => FormatTime(DateAdd(Tempo.LocalStamp(epoch), addDays, "D"), "yyyy-MM-dd")

    ; Chave da hora local para o nome dos arquivos de log ("20261218-10").
    static HourKey(epoch) => FormatTime(Tempo.LocalStamp(epoch), "yyyyMMdd-HH")

    ; Epoch de um arquivo (data de modificacao).
    static FileEpoch(path) => DateDiff(FileGetTime(path, "M"), Tempo.Origin, "S") - Tempo.LocalOffset()
}

class Jsn {
    ; Texto compacto; remove caracteres de controle que invalidariam o JSON.
    static Dump(value) {
        text := JSON.stringify(value, 0)
        return RegExReplace(text, "[\x00-\x08\x0B\x0C\x0E-\x1F]")
    }

    ; O parser do JSON.ahk e tolerante; aqui exigimos objeto/lista com os fechamentos certos.
    static Load(text) {
        t := Trim(text, " `t`r`n")
        first := SubStr(t, 1, 1)
        last := SubStr(t, -1)
        if !((first = "{" && last = "}") || (first = "[" && last = "]"))
            throw Error("JSON inválido")
        return JSON.parse(t)
    }

    static Bool(value) => value ? JSON.true : JSON.false
    static Null => JSON.null
}

class Fs {
    ; Grava em .tmp e troca de nome, para nunca deixar arquivo pela metade.
    static WriteAtomic(path, text) {
        SplitPath(path, , &dir)
        if (dir != "" && !DirExist(dir))
            DirCreate(dir)
        tmp := path ".tmp"
        f := FileOpen(tmp, "w", "UTF-8-RAW")
        if !IsObject(f)
            throw OSError(A_LastError, "WriteAtomic")
        try {
            f.Write(text)
            f.Close()
            FileMove(tmp, path, 1)
        } catch as e {
            try f.Close()
            try FileDelete(tmp)
            throw e
        }
    }

    static WriteBytesAtomic(path, buf, size) {
        tmp := path ".tmp"
        f := FileOpen(tmp, "w")
        if !IsObject(f)
            throw OSError(A_LastError, "WriteBytesAtomic")
        try {
            f.RawWrite(buf, size)
            f.Close()
            FileMove(tmp, path, 1)
        } catch as e {
            try f.Close()
            try FileDelete(tmp)
            throw e
        }
    }

    ; Le texto UTF-8; devolve "" se o arquivo nao existe. Remove BOM.
    static ReadText(path) {
        if !FileExist(path)
            return ""
        text := FileRead(path, "UTF-8")
        return (SubStr(text, 1, 1) = Chr(0xFEFF)) ? SubStr(text, 2) : text
    }

    static EnsureDir(path) {
        if !DirExist(path)
            DirCreate(path)
    }

    static IsFile(path) {
        attr := FileExist(path)
        return attr != "" && !InStr(attr, "D")
    }

    ; Verdadeiro se rel (caminho relativo) nao sai da pasta (sem "..", sem unidade, nao absoluto).
    static InsideFolder(rel) {
        if (rel = "" || InStr(rel, ":") || RegExMatch(rel, "^[\\/]"))
            return false
        for part in StrSplit(StrReplace(rel, "/", "\"), "\") {
            if (part = "..")
                return false
        }
        return true
    }
}

class Str {
    static Truncate(text, n) {
        if (StrLen(text) <= n)
            return text
        cut := n
        if (cut > 0 && Ord(SubStr(text, cut, 1)) >= 0xD800 && Ord(SubStr(text, cut, 1)) <= 0xDBFF)
            cut -= 1
        return SubStr(text, 1, cut) "…"
    }

    static Trim(text) => Trim(text, " `t`r`n")
}

class Util {
    ; Id curto e imprevisivel: prefixo + 10 caracteres hexadecimais (BCryptGenRandom).
    static NewId(prefix) {
        buf := Buffer(5)
        if DllCall("bcrypt\BCryptGenRandom", "ptr", 0, "ptr", buf, "uint", 5, "uint", 2, "uint") != 0
            throw Error("sem fonte de aleatoriedade")
        hex := ""
        loop 5
            hex .= Format("{:02x}", NumGet(buf, A_Index - 1, "UChar"))
        return prefix hex
    }

    static Clone(value) {
        switch Type(value) {
            case "Map":
                out := Map()
                for k, v in value
                    out[k] := Util.Clone(v)
                return out
            case "Array":
                out := []
                for v in value
                    out.Push(Util.Clone(v))
                return out
            default:
                return value
        }
    }

    ; Ordena (estavel) um array pelo comparador cmp(a, b) -> negativo/0/positivo. Devolve novo array.
    static Sorted(arr, cmp) {
        out := []
        for item in arr {
            lo := 1
            hi := out.Length + 1
            while (lo < hi) {
                mid := (lo + hi) // 2
                if (cmp(out[mid], item) <= 0)
                    lo := mid + 1
                else
                    hi := mid
            }
            out.InsertAt(lo, item)
        }
        return out
    }

    static Min(a, b) => a < b ? a : b
    static Max(a, b) => a > b ? a : b

    ; Le um Map opcionalmente: chave ausente ou vazia devolve o padrao.
    static Get(m, key, default := "") => (m.Has(key) && m[key] != "") ? m[key] : default

    ; Verdadeiro se v e um inteiro nao negativo (numero ou texto so com digitos).
    static IsNonNegInt(v) {
        if (Type(v) = "Integer")
            return v >= 0
        return Type(v) = "String" && RegExMatch(v, "^\d{1,15}$")
    }

    static MemoryMB() {
        size := 72
        pmc := Buffer(size, 0)
        NumPut("UInt", size, pmc, 0)
        if !DllCall("psapi\GetProcessMemoryInfo", "ptr", DllCall("GetCurrentProcess", "ptr"), "ptr", pmc, "uint", size)
            return 0
        return Round(NumGet(pmc, 16, "UPtr") / 1048576, 1)
    }
}

; Espera (deixando os timers rodarem) ate cond() ser verdadeira ou o prazo acabar.
WaitFor(cond, timeoutMs := 10000) {
    start := A_TickCount
    while (A_TickCount - start < timeoutMs) {
        if cond()
            return true
        Sleep(25)
    }
    return !!cond()
}
