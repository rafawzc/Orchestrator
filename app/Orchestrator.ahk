#Requires AutoHotkey v2.0
#Warn All, StdOut  ; avisos nunca viram caixa de mensagem na tela
#SingleInstance Off  ; a segunda execucao e tratada abaixo: so traz a janela existente para a frente
#Warn LocalSameAsGlobal, Off  ; so para a biblioteca de terceiros (nao editada)
#Include "%A_LineFile%\..\lib\vendor\WebView2\WebView2.ahk"
#Warn LocalSameAsGlobal, StdOut
#Include "%A_LineFile%\..\lib\core\bridge.ahk"
#Include "%A_LineFile%\..\lib\core\applog.ahk"

; Orquestrador de bots AutoHotkey: motor em AHK v2 + interface HTML dentro de um WebView2.
; Contrato com a interface: docs\BRIDGE.md. Testes: tests\run_tests.ahk.

global WindowTitle := "Orquestrador de Bots"
global MutexName := "Local\OrchestratorAHK_v3"
global appCtx := "", appBridge := "", appWin := "", appCtl := "", appWv := "", appQuitting := false

Main()

Main() {
    global appCtx, appBridge, appWin
    EnsureSingleInstance()
    SetWorkingDir(A_ScriptDir)
    root := RegExReplace(A_ScriptDir, "\\[^\\]+$")
    SetupTray()
    webDir := root "\data\webview"
    CleanDir(webDir)  ; o perfil do navegador e descartavel (como na versao Go)
    appBridge := Bridge()
    appCtx := AppContext(root, appBridge)
    appBridge.router := Router(appCtx)
    appCtx.Logf := LogLine
    AppLog.Prune(appCtx.cfg.DataDir, Tempo.Epoch())
    appCtx.shutdownFn := QuitApp
    appCtx.hideFn := HideWindow
    appCtx.themeFn := (dark) => ApplyWindowTheme(appWin, dark)
    appCtx.PruneNow()
    OnExit(OnAppExit)
    appWin := CreateWindow()
    if !StartWebView(appWin, webDir, root)
        QuitApp()
    SetTimer(() => appCtx.Maintenance(), 2000)
}

; Segunda execucao: ativa a janela da primeira e sai.
EnsureSingleInstance() {
    global MutexName, WindowTitle
    DllCall("CreateMutexW", "ptr", 0, "int", 1, "wstr", MutexName, "ptr")
    if (A_LastError != 183)  ; ERROR_ALREADY_EXISTS
        return
    prev := A_DetectHiddenWindows
    DetectHiddenWindows(true)
    hwnd := WinExist(WindowTitle " ahk_class AutoHotkeyGUI")
    DetectHiddenWindows(prev)
    if hwnd {
        WinShow("ahk_id " hwnd)
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            WinRestore("ahk_id " hwnd)
        WinActivate("ahk_id " hwnd)
    }
    ExitApp()
}

CreateWindow() {
    global WindowTitle
    g := Gui("+Resize +MinSize960x600", WindowTitle)
    ApplyWindowTheme(g, UiPrefs.IsDark(appCtx.uiTheme))  ; antes do Show: sem barra branca piscando
    g.OnEvent("Close", OnWindowClose)
    g.OnEvent("Size", OnWindowSize)
    w := Min(1400, Round(A_ScreenWidth * 0.9))
    h := Min(900, Round(A_ScreenHeight * 0.88))
    g.Show("w" w " h" h)
    return g
}

StartWebView(g, dataDir, root) {
    global appCtl, appWv, appBridge, appCtx
    dll := A_ScriptDir "\lib\vendor\WebView2\" (A_PtrSize = 8 ? "64bit" : "32bit") "\WebView2Loader.dll"
    try {
        appCtl := WebView2.CreateControllerAsync(g.Hwnd, 0, dataDir, "", dll).await2()
        appWv := appCtl.CoreWebView2
        s := appWv.Settings
        s.AreDevToolsEnabled := false
        s.AreDefaultContextMenusEnabled := false
        s.IsStatusBarEnabled := false
        ; Segredos sao digitados na interface: o navegador nao deve oferecer salvar senha nem autopreencher.
        try s.IsPasswordAutosaveEnabled := false
        try s.IsGeneralAutofillEnabled := false
        s.IsZoomControlEnabled := false
        appWv.SetVirtualHostNameToFolderMapping("orchestrator.app", A_ScriptDir "\web", 1)
        ; Logos dos bots (bot.json "logo"): so a pasta assets\logos, que fica so na maquina.
        ; DENY_CORS (2): a pagina carrega as imagens em <img>, mas nao le os arquivos por fetch.
        if DirExist(root "\assets\logos")
            appWv.SetVirtualHostNameToFolderMapping("orchestrator.logos", root "\assets\logos", 2)
        appWv.add_WebMessageReceived(OnWebMessage)
        appWv.add_NavigationStarting(OnNavigationStarting)
        appWv.add_NewWindowRequested(OnNewWindow)
        appBridge.post := (text) => appWv.PostWebMessageAsJson(text)
        try appCtx.webview2Version := appWv.Environment.BrowserVersionString
        ; O perfil do WebView2 é apagado a cada abertura: o tema salvo chega à página por aqui,
        ; antes do primeiro script dela (valor de uma lista fixa, nunca texto livre).
        appWv.AddScriptToExecuteOnDocumentCreatedAsync('window.__orchTheme = "' appCtx.uiTheme '";').await2()
        appWv.Navigate("https://orchestrator.app/index.html")
    } catch as e {
        MsgBox("Não foi possível abrir a interface (WebView2).`n`n" e.Message "`n`nVerifique se o Microsoft Edge WebView2 Runtime está instalado.", WindowTitle, "Iconx")
        return false
    }
    return true
}

; So aceita mensagens da pagina do proprio aplicativo.
OnWebMessage(sender, args) {
    global appBridge
    if !Bridge.TrustedSource(args.Source)
        return
    appBridge.OnRaw(args.WebMessageAsJson)
}

; A janela nunca sai de https://orchestrator.app.
OnNavigationStarting(sender, args) {
    if !Bridge.TrustedNavigation(args.Uri)
        args.Cancel := true
}

; Nenhuma janela nova (links externos, window.open): marca como tratado e nao abre nada.
OnNewWindow(sender, args) {
    args.Handled := true
}

OnWindowSize(g, minMax, width, height) {
    global appCtl
    if (minMax = -1 || !IsObject(appCtl))
        return
    try appCtl.Fill()
}

; X: esconde na bandeja se ha bots rodando; senao pergunta antes de encerrar.
OnWindowClose(g) {
    global appCtx, WindowTitle
    if (appCtx.runner.runs.Count > 0) {
        HideWindow()
        TrayTip("Os bots continuam rodando. Use o ícone da bandeja para reabrir ou encerrar.", WindowTitle)
        return true
    }
    if (MsgBox("Encerrar o orquestrador?", WindowTitle, "YesNo Icon?") = "Yes")
        QuitApp()
    return true
}

; Barra de título do Windows no mesmo tema da interface (Windows 10 1809+ e 11).
; DWMWA_USE_IMMERSIVE_DARK_MODE = 20 (19 nas builds antigas do Windows 10).
ApplyWindowTheme(g, dark) {
    static DarkBg := "07090A", LightBg := "ECE9E2"  ; = --bg do tema em web\css\tokens.css
    if !IsObject(g)
        return
    g.BackColor := dark ? DarkBg : LightBg
    value := dark ? 1 : 0
    if DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "int", 20, "int*", value, "int", 4)
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", g.Hwnd, "int", 19, "int*", value, "int", 4)
    ; SWP_NOSIZE|SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE|SWP_FRAMECHANGED: redesenha a moldura já
    DllCall("SetWindowPos", "ptr", g.Hwnd, "ptr", 0, "int", 0, "int", 0, "int", 0, "int", 0, "uint", 0x37)
}

HideWindow(*) {
    global appWin
    appWin.Hide()
}

ShowWindow(*) {
    global appWin
    appWin.Show()
    if (WinGetMinMax("ahk_id " appWin.Hwnd) = -1)
        WinRestore("ahk_id " appWin.Hwnd)
    WinActivate("ahk_id " appWin.Hwnd)
}

SetupTray() {
    global WindowTitle
    A_IconTip := WindowTitle
    A_TrayMenu.Delete()
    A_TrayMenu.Add("Abrir", ShowWindow)
    A_TrayMenu.Add("Encerrar", QuitApp)
    A_TrayMenu.Default := "Abrir"
    A_TrayMenu.ClickCount := 1
}

; Para os bots (Job Object), grava os dados e sai. Pode ser chamada mais de uma vez.
QuitApp(*) {
    global appQuitting
    if appQuitting
        return
    appQuitting := true
    ExitApp()
}

OnAppExit(reason, code) {
    global appCtx, appCtl
    try appCtx.Shutdown()
    try appCtl.Close()
    try CleanDir(appCtx.cfg.DataDir "\webview")
}

CleanDir(path) {
    if !DirExist(path)
        return
    try {
        DirDelete(path, true)
    } catch as e {
        LogLine("não foi possível limpar " path ": " e.Message)
    }
}

; Diagnostico tecnico em data\orchestrator-AAAAMMDD.log (mascarado, 1 MB, 24 h; ver AppLog).
LogLine(text) {
    global appCtx
    if IsObject(appCtx)
        AppLog.Append(appCtx.cfg.DataDir, text, Tempo.Epoch())
}
