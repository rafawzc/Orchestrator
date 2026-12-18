#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\util.ahk"
; Preferências da janela que precisam sobreviver ao perfil do WebView2 (apagado a cada abertura).
; Hoje: só o tema ("light", "dark" ou "system"). Nada pessoal é gravado aqui.

class UiPrefs {
    static Themes := ["light", "dark", "system"]
    static FileName := "ui_prefs.json"

    static ValidTheme(theme) {
        for t in UiPrefs.Themes
            if (theme == t)
                return true
        return false
    }

    static LoadTheme(dataDir) {
        path := dataDir "\" UiPrefs.FileName
        try {
            if FileExist(path) {
                m := Jsn.Load(FileRead(path, "UTF-8"))
                if (Type(m) = "Map" && m.Has("theme") && UiPrefs.ValidTheme(m["theme"]))
                    return m["theme"]
            }
        }
        return "system"
    }

    static SaveTheme(dataDir, theme) {
        if !UiPrefs.ValidTheme(theme)
            throw ValueError("tema inválido")
        Fs.WriteAtomic(dataDir "\" UiPrefs.FileName, Jsn.Dump(Map("theme", theme)))
    }

    ; Tema "system": segue o modo de apps do Windows (Configurações > Personalização > Cores).
    static SystemIsDark() {
        try return RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme") = 0
        return true
    }

    static IsDark(theme) => theme = "dark" || (theme = "system" && UiPrefs.SystemIsDark())
}
