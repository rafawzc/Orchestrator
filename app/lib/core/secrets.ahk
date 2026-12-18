#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\handoff.ahk"
; Cofre de segredos (docs\BOT-PANEL.md, 5.4 e 9, classe C). O texto do segredo so sai daqui para o stdin do bot.
;
; Backends (Write/Read/Remove por bot e campo; lancam Error se falharem):
;   CredManBackend  Windows Credential Manager (advapi32), credencial generica.
;   DpapiBackend    DPAPI no escopo do usuario (crypt32) em <pasta>\<bot>.secrets (hex do blob cifrado).
; SecretVault tenta o primeiro e cai no segundo se a gravacao falhar. Os backends sao injetaveis nos testes.
; Mensagens de erro nunca carregam o texto do segredo.

; Ids que viram nome de credencial ou de arquivo: so o formato estrito dos ids de bot e de campo.
class SecretIds {
    static Check(botId, field) {
        if (Type(botId) != "String" || !RegExMatch(botId, "^[A-Za-z0-9_-]{1,64}\z")
            || Type(field) != "String" || !RegExMatch(field, "^[a-z][a-z0-9_]{0,39}\z"))
            throw Error("identificador inválido")
    }
}

class CredManBackend {
    static Name := "credman"
    Name => CredManBackend.Name   ; o cofre le o nome na instancia
    static TypeGeneric := 1
    static PersistLocalMachine := 2
    static ErrNotFound := 1168

    static Target(botId, field) {
        SecretIds.Check(botId, field)
        return "OrchestratorV2/" botId "/" field
    }

    ; CREDENTIALW: Flags, Type, TargetName, Comment, LastWritten(8), BlobSize, (pad), Blob, Persist, ...
    ; Os deslocamentos dependem do tamanho do ponteiro (x64: 32/40/48; x86: 24/28/32).
    Write(botId, field, text) {
        target := CredManBackend.Target(botId, field)
        p := A_PtrSize
        targetBuf := Buffer((StrLen(target) + 1) * 2, 0)
        StrPut(target, targetBuf, "UTF-16")
        size := StrLen(text) * 2
        blob := Buffer(Max(size, 2), 0)
        if (size > 0)
            StrPut(text, blob, StrLen(text), "UTF-16")
        cred := Buffer(96, 0)  ; CREDENTIALW tem 80 bytes (x64)
        NumPut("UInt", CredManBackend.TypeGeneric, cred, 4)
        NumPut("Ptr", targetBuf.Ptr, cred, 8)
        NumPut("UInt", size, cred, 16 + 2 * p)
        NumPut("Ptr", blob.Ptr, cred, 16 + 3 * p)
        NumPut("UInt", CredManBackend.PersistLocalMachine, cred, 16 + 4 * p)
        ok := DllCall("advapi32\CredWriteW", "Ptr", cred, "UInt", 0, "Int")
        err := A_LastError
        CredManBackend.Wipe(blob)
        if !ok
            throw OSError(err, "CredWriteW")
    }

    ; "" se a credencial nao existe.
    Read(botId, field) {
        target := CredManBackend.Target(botId, field)
        ok := DllCall("advapi32\CredReadW", "WStr", target, "UInt", CredManBackend.TypeGeneric, "UInt", 0, "Ptr*", &pCred := 0, "Int")
        err := A_LastError
        if !ok {
            if (err = CredManBackend.ErrNotFound)
                return ""
            throw OSError(err, "CredReadW")
        }
        try {
            p := A_PtrSize
            size := NumGet(pCred, 16 + 2 * p, "UInt")
            blob := NumGet(pCred, 16 + 3 * p, "Ptr")
            return size > 0 ? StrGet(blob, size // 2, "UTF-16") : ""
        } finally {
            DllCall("advapi32\CredFree", "Ptr", pCred)
        }
    }

    Remove(botId, field) {
        target := CredManBackend.Target(botId, field)
        ok := DllCall("advapi32\CredDeleteW", "WStr", target, "UInt", CredManBackend.TypeGeneric, "UInt", 0, "Int")
        err := A_LastError
        if (!ok && err != CredManBackend.ErrNotFound)
            throw OSError(err, "CredDeleteW")
    }

    static Wipe(buf) => DllCall("ntdll\RtlZeroMemory", "Ptr", buf, "UPtr", buf.Size)
}

class DpapiBackend {
    static Name := "dpapi"
    Name => DpapiBackend.Name   ; o cofre le o nome na instancia
    static UiForbidden := 1  ; CRYPTPROTECT_UI_FORBIDDEN

    __New(dir) {
        this.dir := dir
    }

    Path(botId) {
        SecretIds.Check(botId, "x")
        return this.dir "\" botId ".secrets"
    }

    Load(botId) {
        text := Fs.ReadText(this.Path(botId))
        if (Trim(text) = "")
            return Map()
        m := Jsn.Load(text)
        if (Type(m) != "Map")
            throw Error("arquivo de segredos inválido")
        return m
    }

    Save(botId, m) {
        path := this.Path(botId)
        if (m.Count = 0) {
            try FileDelete(path)
            return
        }
        Fs.WriteAtomic(path, Jsn.Dump(m))
    }

    Write(botId, field, text) {
        SecretIds.Check(botId, field)
        m := this.Load(botId)
        m[field] := DpapiBackend.Protect(text)
        this.Save(botId, m)
    }

    Read(botId, field) {
        m := this.Load(botId)
        return m.Has(field) ? DpapiBackend.Unprotect(m[field]) : ""
    }

    Remove(botId, field) {
        m := this.Load(botId)
        if !m.Has(field)
            return
        m.Delete(field)
        this.Save(botId, m)
    }

    ; DATA_BLOB: DWORD cbData; BYTE *pbData (o ponteiro fica alinhado).
    static Blob(ptr, size) {
        b := Buffer(2 * A_PtrSize, 0)
        NumPut("UInt", size, b, 0)
        NumPut("Ptr", ptr, b, A_PtrSize)
        return b
    }

    static Protect(text) {
        size := StrLen(text) * 2
        plain := Buffer(Max(size, 2), 0)
        if (size > 0)
            StrPut(text, plain, StrLen(text), "UTF-16")
        inBlob := DpapiBackend.Blob(plain.Ptr, size)
        outBlob := Buffer(2 * A_PtrSize, 0)
        ok := DllCall("crypt32\CryptProtectData", "Ptr", inBlob, "Ptr", 0, "Ptr", 0, "Ptr", 0, "Ptr", 0,
            "UInt", DpapiBackend.UiForbidden, "Ptr", outBlob, "Int")
        err := A_LastError
        CredManBackend.Wipe(plain)
        if !ok
            throw OSError(err, "CryptProtectData")
        return DpapiBackend.TakeHex(outBlob)
    }

    static Unprotect(hex) {
        n := StrLen(hex) // 2
        cipher := Buffer(Max(n, 1), 0)
        loop n
            NumPut("UChar", Integer("0x" SubStr(hex, 2 * A_Index - 1, 2)), cipher, A_Index - 1)
        inBlob := DpapiBackend.Blob(cipher.Ptr, n)
        outBlob := Buffer(2 * A_PtrSize, 0)
        ok := DllCall("crypt32\CryptUnprotectData", "Ptr", inBlob, "Ptr", 0, "Ptr", 0, "Ptr", 0, "Ptr", 0,
            "UInt", DpapiBackend.UiForbidden, "Ptr", outBlob, "Int")
        err := A_LastError
        if !ok
            throw OSError(err, "CryptUnprotectData")
        size := NumGet(outBlob, 0, "UInt")
        ptr := NumGet(outBlob, A_PtrSize, "Ptr")
        try {
            return size > 0 ? StrGet(ptr, size // 2, "UTF-16") : ""
        } finally {
            DllCall("ntdll\RtlZeroMemory", "Ptr", ptr, "UPtr", size)
            DllCall("LocalFree", "Ptr", ptr)
        }
    }

    ; Converte o blob de saida em hex e libera a memoria do sistema.
    static TakeHex(blob) {
        size := NumGet(blob, 0, "UInt")
        ptr := NumGet(blob, A_PtrSize, "Ptr")
        hex := ""
        loop size
            hex .= Format("{:02x}", NumGet(ptr, A_Index - 1, "UChar"))
        DllCall("LocalFree", "Ptr", ptr)
        return hex
    }
}

class SecretVault {
    ; primary/fallback: backends. A gravacao vai para o primeiro; se falhar, para o segundo.
    __New(primary, fallback) {
        this.primary := primary
        this.fallback := fallback
    }

    ; Grava e devolve o nome do backend usado. Lanca Error se os dois falharem.
    Set(botId, field, text) {
        try {
            this.primary.Write(botId, field, text)
            try this.fallback.Remove(botId, field)
            return this.primary.Name
        } catch {
            this.fallback.Write(botId, field, text)
            return this.fallback.Name
        }
    }

    ; store: onde o JSON diz que esta (tenta primeiro); cai no outro se nao achar. "" se o segredo nao existe.
    ; Lanca Error se nao achou e algum backend nao pode ser lido (ausente e ilegivel nao se confundem).
    Get(botId, field, store := "") {
        order := store = this.fallback.Name ? [this.fallback, this.primary] : [this.primary, this.fallback]
        unreadable := false
        for b in order {
            try {
                text := b.Read(botId, field)
                if (text != "")
                    return text
            } catch {
                unreadable := true
            }
        }
        if unreadable
            throw Error("não foi possível ler o segredo")
        return ""
    }

    ; Apaga dos dois backends. store: onde o JSON diz que esta; a remocao la precisa dar certo (a do outro e
    ; so limpeza). Sem store, a ausencia precisa ser confirmada lendo de volta. Lanca Error se nao der.
    Delete(botId, field, store := "") {
        hinted := store = this.fallback.Name ? this.fallback : (store = this.primary.Name ? this.primary : "")
        for b in [this.primary, this.fallback] {
            try {
                b.Remove(botId, field)
            } catch {
                if (b == hinted)
                    throw Error("não foi possível apagar o segredo")
            }
        }
        if (!IsObject(hinted) && this.Get(botId, field) != "")
            throw Error("não foi possível apagar o segredo")
    }
}
