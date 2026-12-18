#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\runner_cmd.ahk"
; Parte do Runner: canal stdin dos bots de protocolo 2 (docs\BOT-PANEL.md, secao 2).
;
; Uma linha JSON por comando, fila de saida limitada por execucao e escrita nao bloqueante:
; o que o pipe nao aceitar fica na fila e e reenviado a cada Pump. Nada daqui vai para log
; (args de comando sao dado real, classe B).

class RunnerSend {
    static MaxCommands := 64
    static MaxQueueBytes := 262144
    static MaxLineBytes := 61440

    __New(runner) {
        this.m := runner
    }

    static Quote(text) => '"' StrReplace(StrReplace(text, "\", "\\"), '"', '\"') '"'

    ; Enfileira um comando e tenta entregar na hora. Devolve o id. Lanca RunnerError:
    ; "no_stdin" (bot sem canal), "not_running", "too_large" ou "queue_full".
    Send(r, cmd, name, args) {
        if !r.hasStdin
            throw RunnerError("no_stdin", "este bot não aceita comandos")
        if (r.finished || !r.proc.hStdin)
            throw RunnerError("not_running", "o bot não está em execução")
        id := r.nextCmdId
        line := '{"cmd":' RunnerSend.Quote(cmd) ',"id":' id (name != "" ? ',"name":' RunnerSend.Quote(name) : "")
            . ',"args":' Jsn.Dump(IsObject(args) ? args : Map()) "}`n"
        len := StrPut(line, "UTF-8") - 1
        if (len > RunnerSend.MaxLineBytes)
            throw RunnerError("too_large", "comando grande demais")
        if (r.outq.Length >= RunnerSend.MaxCommands || r.outBytes + len > RunnerSend.MaxQueueBytes)
            throw RunnerError("queue_full", "fila de comandos cheia")
        buf := Buffer(len + 1)  ; +1: StrPut grava o terminador nulo
        StrPut(line, buf, "UTF-8")
        r.nextCmdId := id + 1
        r.outq.Push({ id: id, buf: buf, len: len, off: 0 })
        r.outBytes += len
        this.Drain(r)
        if !r.proc.hStdin
            throw RunnerError("not_running", "o bot não está em execução")
        return id
    }

    ; Escreve o que o pipe aceitar, na ordem. Pipe quebrado: descarta a fila e fecha o stdin.
    Drain(r) {
        while (r.outq.Length > 0) {
            e := r.outq[1]
            n := r.proc.WriteStdin(e.buf, e.off, e.len - e.off)
            if (n < 0) {
                this.Discard(r)
                return
            }
            e.off += n
            r.outBytes -= n
            if (e.off < e.len)
                return
            this.Wipe(e)
            r.outq.RemoveAt(1)
        }
    }

    ; Pipe quebrado: descarta a fila (zerando os buffers) e avisa uma vez, so com a quantidade.
    Discard(r) {
        dropped := r.outq.Length
        this.Wipe(r)
        r.proc.CloseStdin()
        if (dropped > 0)
            this.m.LogRun(r.exec, "WARN", "O bot parou de ler comandos; " dropped " comando(s) descartado(s)")
    }

    ; Tira da fila o comando id que ainda nao teve nenhum byte escrito (tempo esgotado: evita executar depois).
    ; Devolve false se ja foi (ao menos em parte) entregue: o resultado e desconhecido.
    Cancel(r, id) {
        for i, e in r.outq {
            if (e.id != id)
                continue
            if (e.off > 0)
                return false
            r.outBytes -= e.len
            this.Wipe(e)
            r.outq.RemoveAt(i)
            return true
        }
        return false
    }

    ; Zera os buffers (podem conter segredos): de um comando ou de toda a fila de uma execucao.
    Wipe(x) {
        if x.HasProp("outq") {
            for e in x.outq
                this.Wipe(e)
            x.outq := []
            x.outBytes := 0
            return
        }
        DllCall("RtlZeroMemory", "ptr", x.buf.Ptr, "uptr", x.buf.Size)
    }
}
