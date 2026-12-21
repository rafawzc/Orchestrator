#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
#Include "%A_LineFile%\..\panel_schema.ahk"
; Descobre os bots dentro de bots\ sem exigir cadastro (porte de internal/bots).
;
; Um bot e um Map com: id, name, description, version, type, path, entry, command (lista,
; opcional), minutes_saved, minutes_per_item, timeout_seconds, close_on_done (0/1) e logo (nome de
; um arquivo de imagem em assets\logos ou "").
; Protocolo 2 (docs\BOT-PANEL.md): o bot.json pode trazer "ui" e "settings", validados por
; PanelSchema. O bot ganha protocol (1 ou 2), ui e settings (Map normalizado ou ""), ui_error
; (motivo curto quando um bloco foi descartado ou "").
; Ajustes da interface ficam em config\bot_settings.json (Map id -> {minutes_saved?,
; minutes_per_item?, timeout_seconds?}), fora das pastas dos bots.

class Discovery {
    static MaxManifestBytes := 262144

    static EntryNames := ["bot.ahk", "main.ahk", "bot.py", "main.py", "bot.bat", "bot.cmd", "bot.ps1", "bot.exe"]

    ; def: {minutesSaved, timeoutSec}. Pastas com "." ou "_" no inicio e copias de backup
    ; (".backup") sao ignoradas.
    static Discover(dir, def, overrides := "") {
        out := []
        if !DirExist(dir)
            return out
        if !IsObject(overrides)
            overrides := Map()
        names := ""
        loop files dir "\*", "D"
            names .= A_LoopFileName "`n"
        seen := Map()
        for name in StrSplit(Sort(RTrim(names, "`n")), "`n") {
            if (name = "" || Discovery.SkipFolder(name))
                continue
            bot := Discovery.Load(dir "\" name, def)
            if (!IsObject(bot) || seen.Has(bot["id"]))
                continue
            seen[bot["id"]] := true
            out.Push(Discovery.Apply(bot, overrides.Get(bot["id"], Map())))
        }
        return Util.Sorted(out, (a, b) => StrCompare(StrLower(a["name"]), StrLower(b["name"])))
    }

    static SkipFolder(name) => SubStr(name, 1, 1) = "." || SubStr(name, 1, 1) = "_" || InStr(name, ".backup")

    static ValidNumber(v) => (Type(v) = "Integer" || Type(v) = "Float") && v >= 0

    static Apply(bot, s) {
        if (s.Has("minutes_saved") && Discovery.ValidNumber(s["minutes_saved"]))
            bot["minutes_saved"] := s["minutes_saved"]
        if (s.Has("minutes_per_item") && Discovery.ValidNumber(s["minutes_per_item"]))
            bot["minutes_per_item"] := s["minutes_per_item"]
        if (s.Has("timeout_seconds") && Discovery.ValidNumber(s["timeout_seconds"]))
            bot["timeout_seconds"] := Integer(s["timeout_seconds"])
        return bot
    }

    static Load(folder, def) {
        m := Discovery.ReadManifest(folder)
        entry := Discovery.FindEntry(folder, Discovery.Text(m, "entry"))
        command := m.Has("command") && Type(m["command"]) = "Array" ? m["command"] : []
        if (entry = "" && command.Length = 0)
            return ""
        SplitPath(folder, &base)
        bot := Map()
        bot["id"] := Discovery.First(Discovery.Text(m, "id"), base)
        bot["name"] := Discovery.First(Discovery.Text(m, "name"), base)
        bot["description"] := Discovery.Text(m, "description")
        bot["logo"] := Discovery.LogoName(Discovery.Text(m, "logo"))
        bot["version"] := Discovery.First(Discovery.Text(m, "version"), "1.0.0")
        bot["type"] := StrLower(Discovery.First(Discovery.Text(m, "type"), Discovery.TypeOf(entry)))
        bot["path"] := folder
        bot["entry"] := entry
        if (command.Length > 0)
            bot["command"] := command
        bot["minutes_saved"] := def.minutesSaved
        bot["minutes_per_item"] := 0
        bot["timeout_seconds"] := def.timeoutSec
        bot["close_on_done"] := 1
        if (m.Has("estimated_minutes_saved") && Discovery.ValidNumber(m["estimated_minutes_saved"]))
            bot["minutes_saved"] := m["estimated_minutes_saved"]
        if (m.Has("minutes_per_item") && Discovery.ValidNumber(m["minutes_per_item"]))
            bot["minutes_per_item"] := m["minutes_per_item"]
        if (m.Has("timeout_seconds") && Discovery.ValidNumber(m["timeout_seconds"]))
            bot["timeout_seconds"] := Integer(m["timeout_seconds"])
        if m.Has("close_on_done")
            bot["close_on_done"] := m["close_on_done"] ? 1 : 0
        try {
            Discovery.ApplyPanel(bot, folder)
        } catch {
            Discovery.SetPanel(bot, Map("ui", "", "settings", "", "error", "esquema invalido"))
        }
        return bot
    }

    ; Valida os blocos ui/settings do bot.json (entrada nao confiavel). Bloco invalido e descartado.
    static ApplyPanel(bot, folder) {
        Discovery.SetPanel(bot, Discovery.ReadPanel(folder))
    }

    static SetPanel(bot, panel) {
        bot["ui"] := panel["ui"]
        bot["settings"] := panel["settings"]
        bot["ui_error"] := panel["error"]
        bot["protocol"] := IsObject(panel["ui"]) || IsObject(panel["settings"]) ? 2 : 1
    }

    static ReadPanel(folder) {
        none := Map("ui", "", "settings", "", "error", "")
        manifest := folder "\bot.json"
        if !FileExist(manifest)
            return none
        if (FileGetSize(manifest) > Discovery.MaxManifestBytes) {
            none["error"] := "bot.json grande demais para validar ui/settings"
            return none
        }
        try text := Fs.ReadText(manifest)
        catch
            return none
        try m := JSON.parse(Trim(text, " `t`r`n"), true)
        catch
            return none
        return Type(m) = "Map" ? PanelSchema.Check(m) : none
    }

    ; Logo do card (bot.json "logo"): so o nome de um arquivo de imagem dentro de assets\logos.
    ; Caminho, ".." ou outra extensao viram "" (o card mostra o traco).
    static LogoName(name) => RegExMatch(name, "i)^[A-Za-z0-9][A-Za-z0-9 _.-]{0,63}\.(png|jpe?g|svg|webp|gif)\z") && !InStr(name, "..") ? name : ""

    static Text(m, key) => (m.Has(key) && Type(m[key]) = "String") ? m[key] : ""

    static First(vals*) {
        for v in vals {
            if (Trim(v) != "")
                return Trim(v)
        }
        return ""
    }

    static ReadManifest(folder) {
        try {
            m := Jsn.Load(Fs.ReadText(folder "\bot.json"))
            return Type(m) = "Map" ? m : Map()
        }
        return Map()
    }

    static TypeOf(entry) {
        SplitPath(entry, , , &ext)
        switch StrLower(ext) {
            case "py":
                return "python"
            case "bat", "cmd":
                return "bat"
            case "ps1":
                return "powershell"
            case "exe":
                return "exe"
            case "":
                return "command"
        }
        return "ahk"
    }

    static FindEntry(folder, declared) {
        if (declared != "" && Fs.InsideFolder(declared)) {
            p := folder "\" StrReplace(declared, "/", "\")
            if Fs.IsFile(p)
                return p
        }
        byName := Map()
        ahk := []
        py := []
        loop files folder "\*", "F" {
            lower := StrLower(A_LoopFileName)
            byName[lower] := A_LoopFilePath
            switch StrLower(A_LoopFileExt) {
                case "ahk":
                    ahk.Push(A_LoopFilePath)
                case "py":
                    py.Push(A_LoopFilePath)
            }
        }
        for n in Discovery.EntryNames {
            if byName.Has(n)
                return byName[n]
        }
        best := Discovery.BestAhk(ahk)
        if (best != "")
            return best
        if (py.Length > 0)
            return Util.Sorted(py, (a, b) => StrCompare(a, b, true))[1]
        return ""
    }

    ; Escolhe o .ahk que parece ser o principal (e nao uma biblioteca).
    static BestAhk(files) {
        best := ""
        bestScore := -1e9
        for f in Util.Sorted(files, (a, b) => StrCompare(a, b, true)) {
            score := Discovery.ScoreAhk(f)
            if (score > bestScore) {
                best := f
                bestScore := score
            }
        }
        return best
    }

    static ScoreAhk(path) {
        try text := StrLower(SubStr(FileRead(path, "UTF-8"), 1, 8192))
        catch
            return -1e9
        score := 0.0
        for kw, pts in Map("#requires", 10, "#singleinstance", 5, "#include", 5) {
            if InStr(text, kw)
                score += pts
        }
        for kw in [" gui", "msgbox", "guishow", "fileappend", "sleep", "loop", "exitapp"] {
            if InStr(text, kw)
                score += 1
        }
        if InStr(text, "::")
            score += 3
        if (SubStr(Trim(text), 1, 6) = "class ")
            score -= 6
        score += Min(FileGetSize(path) / 4096, 4)
        return score
    }
}

; Lista atual de bots e os ajustes feitos pela interface.
class Catalog {
    __New(cfg) {
        this.dir := cfg.BotsDir
        this.settingsFile := cfg.ConfigDir "\bot_settings.json"
        this.def := { minutesSaved: cfg.DefaultMinutesSaved, timeoutSec: cfg.DefaultTimeoutSec }
        this.settingsMap := Map()
        this.items := []
        this.Warning := ""
        try {
            text := Fs.ReadText(this.settingsFile)
            if (Trim(text) != "") {
                v := Jsn.Load(text)
                if (Type(v) = "Map")
                    this.settingsMap := v
            }
        } catch as e {
            this.Warning := "bot_settings.json inválido, ajustes ignorados (" e.Message ")"
        }
        this.Refresh()
    }

    ; Relê a pasta bots\.
    Refresh() {
        this.items := Discovery.Discover(this.dir, this.def, this.settingsMap)
        return this.List()
    }

    List() {
        out := []
        for b in this.items
            out.Push(b)
        return out
    }

    Lookup(id) {
        for b in this.items {
            if (b["id"] = id)
                return b
        }
        return ""
    }

    ; Bot com bloco "ui" valido (nao pode entrar em cadeia).
    HasUi(id) {
        b := this.Lookup(id)
        return IsObject(b) && IsObject(b["ui"])
    }

    SettingsFor(id) => this.settingsMap.Has(id) ? Util.Clone(this.settingsMap[id]) : Map()

    ; Grava os ajustes de um bot e recarrega o catalogo. Lanca erro se nao salvar.
    SaveSettings(id, s) {
        if !IsObject(this.Lookup(id))
            throw Error("bot não encontrado")
        next := Util.Clone(this.settingsMap)
        next[id] := s
        Fs.WriteAtomic(this.settingsFile, JSON.stringify(next))
        this.settingsMap := next
        this.Refresh()
    }
}
