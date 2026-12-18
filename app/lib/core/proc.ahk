#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Processos de bots via Win32 (x64): CreateProcessW suspenso, stdout/stderr num pipe anonimo,
; Job Object por execucao com KILL_ON_JOB_CLOSE e leitura nao bloqueante.

class Proc {
    static CREATE_SUSPENDED := 0x4
    static CREATE_UNICODE_ENVIRONMENT := 0x400
    static CREATE_NO_WINDOW := 0x08000000
    static STARTF_USESTDHANDLES := 0x100
    static JOB_LIMIT_KILL_ON_CLOSE := 0x2000
    static JOB_EXTENDED_INFO_CLASS := 9
    static StdinPipeBytes := 65536
    static StdinChunk := 16384

    hProcess := 0
    hJob := 0
    hRead := 0
    hStdin := 0
    pid := 0
    jobError := ""
    eof := false

    ; Inicia argv (lista) em cwd com o ambiente atual mais envExtra (Map). Fica suspenso
    ; ate entrar no Job Object e so entao e retomado. Lanca Error se nao conseguir iniciar.
    static Spawn(argv, cwd, envExtra, withStdin := false) {
        if (A_PtrSize != 8)
            throw Error("somente AutoHotkey 64 bits")
        p := Proc()
        outPipe := Proc.MakePipe(true, 1 << 20)
        try {
            inPipe := withStdin ? Proc.MakePipe(false, Proc.StdinPipeBytes) : ""
        } catch as e {
            Proc.CloseAll(outPipe)
            throw e
        }
        si := Buffer(104, 0)
        NumPut("UInt", 104, si, 0)
        NumPut("UInt", Proc.STARTF_USESTDHANDLES, si, 60)
        hNul := IsObject(inPipe) ? 0 : Proc.OpenNul()  ; bot de protocolo 1: stdin e o dispositivo NUL
        NumPut("Ptr", IsObject(inPipe) ? inPipe[2] : hNul, si, 80)  ; hStdInput
        NumPut("Ptr", outPipe[2], si, 88)
        NumPut("Ptr", outPipe[2], si, 96)
        pi := Buffer(24, 0)
        cmd := Proc.CommandLine(argv)
        cmdBuf := Buffer((StrLen(cmd) + 1) * 2, 0)
        StrPut(cmd, cmdBuf, "UTF-16")
        env := Proc.EnvironmentBlock(envExtra)
        flags := Proc.CREATE_SUSPENDED | Proc.CREATE_NO_WINDOW | Proc.CREATE_UNICODE_ENVIRONMENT
        ok := DllCall("CreateProcessW", "ptr", 0, "ptr", cmdBuf, "ptr", 0, "ptr", 0, "int", 1, "uint", flags,
            "ptr", env, "wstr", cwd, "ptr", si, "ptr", pi)
        err := A_LastError
        DllCall("CloseHandle", "ptr", outPipe[2])  ; sem a ponta de escrita aqui, o fim do processo vira EOF
        if IsObject(inPipe)
            DllCall("CloseHandle", "ptr", inPipe[2])
        if hNul
            DllCall("CloseHandle", "ptr", hNul)
        if !ok {
            Proc.CloseAll(outPipe, 1)
            if IsObject(inPipe)
                Proc.CloseAll(inPipe, 1)
            throw OSError(err, "CreateProcessW")
        }
        p.hProcess := NumGet(pi, 0, "Ptr")
        hThread := NumGet(pi, A_PtrSize, "Ptr")
        p.pid := NumGet(pi, 2 * A_PtrSize, "UInt")
        p.hRead := outPipe[1]
        p.hStdin := IsObject(inPipe) ? inPipe[1] : 0
        p.AssignJob()
        resumed := DllCall("ResumeThread", "ptr", hThread, "uint")
        DllCall("CloseHandle", "ptr", hThread)
        if (resumed = 0xFFFFFFFF) {
            p.Kill()
            p.Close()
            throw Error("não foi possível retomar o processo")
        }
        return p
    }

    ; Abre "NUL" para leitura, herdavel. Devolve 0 se nao conseguir (o filho fica sem stdin valido, como antes).
    static OpenNul() {
        sa := Buffer(24, 0)
        NumPut("UInt", 24, sa, 0)
        NumPut("Int", 1, sa, 16)
        h := DllCall("CreateFileW", "wstr", "NUL", "uint", 0x80000000, "uint", 3, "ptr", sa, "uint", 3, "uint", 0, "ptr", 0, "ptr")
        return h = -1 ? 0 : h
    }

    ; Pipe anonimo [ponta do host, ponta do filho]. A ponta do host nao e herdavel; a de escrita do host
    ; (stdin do bot) fica em modo nao bloqueante (PIPE_NOWAIT) para o host nunca travar.
    static MakePipe(hostReads, size) {
        sa := Buffer(24, 0)
        NumPut("UInt", 24, sa, 0)
        NumPut("Int", 1, sa, 16)
        hRead := 0
        hWrite := 0
        if !DllCall("CreatePipe", "ptr*", &hRead, "ptr*", &hWrite, "ptr", sa, "uint", size)
            throw OSError(A_LastError, "CreatePipe")
        pipe := hostReads ? [hRead, hWrite] : [hWrite, hRead]
        DllCall("SetHandleInformation", "ptr", pipe[1], "uint", 1, "uint", 0)
        if hostReads
            return pipe
        mode := 1  ; PIPE_NOWAIT
        if !DllCall("SetNamedPipeHandleState", "ptr", pipe[1], "uint*", &mode, "ptr", 0, "ptr", 0) {
            err := A_LastError
            Proc.CloseAll(pipe)
            throw OSError(err, "SetNamedPipeHandleState")
        }
        return pipe
    }

    ; Fecha as pontas de um pipe (so a do host se hostOnly).
    static CloseAll(pipe, hostOnly := 0) {
        for i, h in pipe {
            if (h && !(hostOnly && i = 2))
                DllCall("CloseHandle", "ptr", h)
        }
    }

    ; Um Job por execucao com KILL_ON_JOB_CLOSE: se o orquestrador cair, todos os bots morrem.
    ; ATENCAO (difere do Go): aqui o handle do job e fechado ao terminar a execucao (Close), o
    ; que tambem mata filhos que o bot deixou para tras. A versao Go usa um unico job global,
    ; que so mata tudo quando o orquestrador termina; filhos orfaos la sobrevivem ate la.
    AssignJob() {
        job := DllCall("CreateJobObjectW", "ptr", 0, "ptr", 0, "ptr")
        if !job {
            this.jobError := "CreateJobObject: " A_LastError
            return
        }
        ; JOBOBJECT_EXTENDED_LIMIT_INFORMATION (x64): 144 bytes; LimitFlags em 16.
        info := Buffer(144, 0)
        NumPut("UInt", Proc.JOB_LIMIT_KILL_ON_CLOSE, info, 16)
        if !DllCall("SetInformationJobObject", "ptr", job, "int", Proc.JOB_EXTENDED_INFO_CLASS, "ptr", info, "uint", 144) {
            this.jobError := "SetInformationJobObject: " A_LastError
            DllCall("CloseHandle", "ptr", job)
            return
        }
        if !DllCall("AssignProcessToJobObject", "ptr", job, "ptr", this.hProcess) {
            this.jobError := "AssignProcessToJobObject: " A_LastError
            DllCall("CloseHandle", "ptr", job)
            return
        }
        this.hJob := job
    }

    ; Regra do CommandLineToArgvW: barras invertidas so contam antes de aspas; as que vem antes
    ; de " (ou da aspa final) sao dobradas e a aspa interna recebe uma barra de escape.
    static Quote(arg) {
        if (arg != "" && !RegExMatch(arg, '[ \t"]'))
            return arg
        out := '"'
        slashes := 0
        loop parse arg {
            if (A_LoopField = "\") {
                slashes += 1
                continue
            }
            if (A_LoopField = '"')
                out .= Proc.Repeat("\", slashes * 2 + 1) '"'
            else
                out .= Proc.Repeat("\", slashes) A_LoopField
            slashes := 0
        }
        return out Proc.Repeat("\", slashes * 2) '"'
    }

    static Repeat(text, n) {
        out := ""
        loop n
            out .= text
        return out
    }

    static CommandLine(argv) {
        out := ""
        for a in argv
            out .= (out = "" ? "" : " ") Proc.Quote(a)
        return out
    }

    ; Bloco de ambiente UTF-16 (variaveis atuais + envExtra), sem tocar no ambiente deste script.
    static EnvironmentBlock(extra) {
        pEnv := DllCall("GetEnvironmentStringsW", "ptr")
        vars := Map()
        p := pEnv
        while true {
            s := StrGet(p, "UTF-16")
            if (s = "")
                break
            p += (StrLen(s) + 1) * 2
            eq := InStr(s, "=", , 2)  ; ignora o "=" inicial de "=C:=C:\"
            name := eq ? SubStr(s, 1, eq - 1) : s
            vars[StrUpper(name)] := s
        }
        DllCall("FreeEnvironmentStringsW", "ptr", pEnv)
        for k, v in extra
            vars[StrUpper(k)] := k "=" v
        text := ""
        for key, line in vars
            text .= line Chr(0)
        text .= Chr(0)
        buf := Buffer(StrLen(text) * 2 + 2, 0)
        StrPut(text, buf, StrLen(text), "UTF-16")
        return buf
    }

    ; Bytes disponiveis no pipe (0 se nada); marca eof se o pipe quebrou.
    Available() {
        avail := 0
        if !DllCall("PeekNamedPipe", "ptr", this.hRead, "ptr", 0, "uint", 0, "ptr", 0, "uint*", &avail, "ptr", 0) {
            this.eof := true
            return 0
        }
        return avail
    }

    ; Le ate buf.Size bytes sem bloquear; devolve quantos leu.
    Read(buf) {
        avail := this.Available()
        if (avail = 0)
            return 0
        want := Min(avail, buf.Size)
        got := 0
        if !DllCall("ReadFile", "ptr", this.hRead, "ptr", buf, "uint", want, "uint*", &got, "ptr", 0) {
            this.eof := true
            return 0
        }
        return got
    }

    ; Escreve ate len bytes de buf (a partir de off) no stdin do bot sem bloquear. Devolve quantos entraram
    ; (0 se o pipe esta cheio) ou -1 se o stdin esta fechado ou o bot nao le mais.
    WriteStdin(buf, off, len) {
        if !this.hStdin
            return -1
        wrote := 0
        if !DllCall("WriteFile", "ptr", this.hStdin, "ptr", buf.Ptr + off, "uint", Min(len, Proc.StdinChunk), "uint*", &wrote, "ptr", 0)
            return -1
        return wrote
    }

    CloseStdin() {
        if this.hStdin {
            DllCall("CloseHandle", "ptr", this.hStdin)
            this.hStdin := 0
        }
    }

    Alive() => DllCall("WaitForSingleObject", "ptr", this.hProcess, "uint", 0, "uint") = 0x102

    ExitCode() {
        code := 0
        if !DllCall("GetExitCodeProcess", "ptr", this.hProcess, "uint*", &code)
            return -1
        return code
    }

    ; Pede para as janelas do processo fecharem (WM_CLOSE); devolve quantas encontrou.
    CloseWindows() {
        prev := A_DetectHiddenWindows
        DetectHiddenWindows(true)
        n := 0
        try {
            for hwnd in WinGetList("ahk_pid " this.pid) {
                try WinClose("ahk_id " hwnd)
                n += 1
            }
        }
        DetectHiddenWindows(prev)
        return n
    }

    ; Encerra a arvore a forca (Job Object; se nao ha job, so o processo).
    Kill() {
        if this.hJob
            return DllCall("TerminateJobObject", "ptr", this.hJob, "uint", 1)
        return DllCall("TerminateProcess", "ptr", this.hProcess, "uint", 1)
    }

    Close() {
        for prop in ["hStdin", "hRead", "hJob", "hProcess"] {
            if this.%prop% {
                DllCall("CloseHandle", "ptr", this.%prop%)
                this.%prop% := 0
            }
        }
    }
}
