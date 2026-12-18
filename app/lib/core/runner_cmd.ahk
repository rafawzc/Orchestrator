#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Montagem da linha de comando dos bots e calculo de ganho (parte do Runner).

class RunnerError extends Error {
    ; kind: "unknown", "already", "not_running", "shutting", "timeout", "infra", "no_stdin", "too_large" "queue_full" ou "config_missing".
    __New(kind, msg) {
        super.__New(msg)
        this.kind := kind
    }
}

class RunnerCmd {
    static BatUnsafeChars := "&|<>^%!"

    ; Mantem o programa do bot dentro da pasta dele: caminho relativo (com separador) e
    ; resolvido na pasta e nao pode sair dela; nome simples vai para o PATH; caminho
    ; absoluto e respeitado como foi declarado.
    static ResolveRelative(folder, argv) {
        prog := argv[1]
        if RegExMatch(prog, "^([A-Za-z]:[\\/]|\\\\)")
            return
        if !Fs.InsideFolder(prog)
            throw RunnerError("infra", "o programa do bot precisa ficar dentro da pasta do bot")
        p := folder "\" StrReplace(prog, "/", "\")
        if (RegExMatch(prog, "[/\\]") || Fs.IsFile(p))
            argv[1] := p
    }

    ; Linha de comando conforme o tipo do bot. ahkPath: caminho do AutoHotkey v2 (ou "").
    static Command(bot, ahkPath) {
        if (bot.Has("command") && bot["command"].Length > 0) {
            argv := []
            for a in bot["command"]
                argv.Push(String(a))
            RunnerCmd.ResolveRelative(bot["path"], argv)
            return argv
        }
        entry := bot["entry"]
        if !Fs.IsFile(entry) {
            SplitPath(entry, &fileName)
            throw RunnerError("infra", "arquivo do bot não encontrado: " fileName)
        }
        switch bot["type"] {
            case "ahk":
                if (ahkPath = "")
                    throw RunnerError("infra", "AutoHotkey não encontrado (instale o AutoHotkey v2 ou coloque o AutoHotkey64.exe em tools\ahk)")
                return [ahkPath, "/ErrorStdOut", entry]
            case "python":
                for name in ["python.exe", "py.exe"] {
                    if (p := RunnerCmd.Which(name))
                        return [p, "-u", entry]
                }
                throw RunnerError("infra", "Python não está instalado nesta máquina")
            case "bat":
                if RegExMatch(entry, "[&|<>^%!]")
                    throw RunnerError("infra", "o caminho do .bat tem caracteres que o cmd interpreta (" RunnerCmd.BatUnsafeChars "); renomeie o arquivo ou a pasta")
                return ["cmd.exe", "/c", entry]
            case "powershell":
                return ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", entry]
            case "exe":
                return [entry]
        }
        throw RunnerError("infra", "tipo de bot desconhecido: " bot["type"])
    }

    static Which(name) {
        for dir in StrSplit(EnvGet("PATH"), ";") {
            if (dir != "" && Fs.IsFile(dir "\" name))
                return RTrim(dir, "\") "\" name
        }
        return ""
    }

    ; Procura o AutoHotkey v2: portatil em tools\ahk, o que roda este script, a instalacao
    ; registrada (usuario atual ou maquina), os caminhos do config e por fim o PATH.
    static FindAhk(cfg) {
        dir := cfg.ToolsDir "\ahk"
        for n in ["AutoHotkey64.exe", "AutoHotkey.exe", "AutoHotkey32.exe"] {
            if Fs.IsFile(dir "\" n)
                return dir "\" n
        }
        if Fs.IsFile(A_AhkPath)
            return A_AhkPath
        for hive in ["HKCU", "HKLM"] {
            try {
                installDir := RegRead(hive "\SOFTWARE\AutoHotkey", "InstallDir")
                for rel in ["\v2\AutoHotkey64.exe", "\v2\AutoHotkey.exe"] {
                    if Fs.IsFile(installDir rel)
                        return installDir rel
                }
            }
        }
        for p in cfg.AhkPaths {
            if Fs.IsFile(p)
                return p
        }
        return RunnerCmd.Which("AutoHotkey64.exe")
    }

    ; Minutos poupados. Com minutos por item, so vale o medido (itens x minutos; sem itens,
    ; zero, para nao inventar ganho). Sem eles, vale o estimado: minutos fixos por execucao
    ; com sucesso. Devolve [minutos, tipo].
    static Gain(bot, exec) {
        perItem := bot["minutes_per_item"]
        if (perItem > 0) {
            items := exec.Get("items", 0)
            return items > 0 ? [items * perItem, "medido"] : [0.0, ""]
        }
        if (exec["status"] = "success" && bot["minutes_saved"] > 0)
            return [bot["minutes_saved"] + 0.0, "estimado"]
        return [0.0, ""]
    }

    static StatusLabel(s) {
        switch s {
            case "success":
                return "sucesso"
            case "failed":
                return "falha"
            case "timeout":
                return "tempo esgotado"
            case "stopped":
                return "parado"
            case "infra_error":
                return "erro ao iniciar"
        }
        return s
    }

    static FormatDuration(ms) {
        sec := ms // 1000
        if (sec < 60)
            return sec "s"
        if (sec < 3600)
            return (sec // 60) "min " Mod(sec, 60) "s"
        return (sec // 3600) "h " Mod(sec // 60, 60) "min"
    }
}
