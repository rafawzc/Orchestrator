#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\config.ahk"
#Include "%A_LineFile%\..\..\lib\core\discovery.ahk"

Test("discovery: ignora pastas _, . e *.backup; ordena por nome", DiscoverySkips)
Test("discovery: entrada por nome conhecido e pontuacao de .ahk", DiscoveryEntryScore)
Test("discovery: bot.json, padroes e entrada fora da pasta", DiscoveryManifest)
Test("discovery: ajustes de bot_settings.json sobrescrevem", DiscoverySettings)
Test("discovery: logo do bot.json aceita so nome de arquivo de imagem", DiscoveryLogo)
Test("config: padroes, valores invalidos e arquivo corrompido", ConfigDefaults)

DiscoverySkips() {
    dir := TempDir("disc")
    for name in ["zeta", "Alfa", "_exemplos", ".oculta", "bot.backup2", "vazia"]
        WriteText(dir "\" name "\bot.ahk", "#Requires AutoHotkey v2.0`n")
    FileDelete(dir "\vazia\bot.ahk")
    DirCreate(dir "\vazia")
    list := Discovery.Discover(dir, { minutesSaved: 0, timeoutSec: 3600 })
    AssertEq(list.Length, 2)
    AssertEq(list[1]["id"], "Alfa", "ordenado sem diferenciar maiusculas")
    AssertEq(list[2]["id"], "zeta")
    AssertEq(list[1]["type"], "ahk")
    AssertEq(list[1]["close_on_done"], 1)
    AssertEq(list[1]["timeout_seconds"], 3600)
}

DiscoveryEntryScore() {
    dir := TempDir("entry")
    WriteText(dir "\a\lib.ahk", "class Util {`n}`n")
    WriteText(dir "\a\principal.ahk", "#Requires AutoHotkey v2.0`n#SingleInstance Force`nSleep 10`nExitApp`n")
    WriteText(dir "\b\bot.ahk", "x := 1`n")
    WriteText(dir "\b\outro.ahk", "#Requires AutoHotkey v2.0`n#SingleInstance Force`n")
    list := Discovery.Discover(dir, { minutesSaved: 0, timeoutSec: 0 })
    AssertTrue(InStr(list[1]["entry"], "principal.ahk"), "pontuacao escolhe o principal")
    AssertTrue(InStr(list[2]["entry"], "bot.ahk"), "nome conhecido vence a pontuacao")
}

DiscoveryManifest() {
    dir := TempDir("man")
    WriteText(dir "\x\bot.json", '{"id":"meu-id","name":"Meu Bot","version":"2.1","estimated_minutes_saved":5,"minutes_per_item":0.5,"timeout_seconds":60,"close_on_done":false,"entry":"src/run.ahk"}')
    WriteText(dir "\x\src\run.ahk", "MsgBox 1")
    WriteText(dir "\y\bot.json", '{"entry":"..\\x\\src\\run.ahk"}')
    WriteText(dir "\y\bot.ahk", "MsgBox 2")
    list := Discovery.Discover(dir, { minutesSaved: 2, timeoutSec: 100 })
    byId := Map()
    for b in list
        byId[b["id"]] := b
    x := byId["meu-id"]
    AssertEq(x["name"], "Meu Bot")
    AssertEq(x["version"], "2.1")
    AssertEq(x["minutes_saved"], 5)
    AssertEq(x["minutes_per_item"], 0.5)
    AssertEq(x["timeout_seconds"], 60)
    AssertEq(x["close_on_done"], 0)
    AssertTrue(InStr(x["entry"], "src\run.ahk"))
    y := byId["y"]
    AssertEq(y["minutes_saved"], 2, "padrao do config")
    AssertTrue(InStr(y["entry"], "\y\bot.ahk"), "entry fora da pasta e recusado")
}

DiscoveryLogo() {
    dir := TempDir("logo")
    casos := Map("ok", '"whatsapp-logo.png"', "svg", '"Pix_1.SVG"', "sub", '"..\\x.png"', "barra", '"a/b.png"',
        "ext", '"logo.exe"', "num", "5", "vazio", '""', "ponto", '".png"', "nl", '"a.png\n"')
    for nome, valor in casos {
        WriteText(dir "\" nome "\bot.json", '{"logo":' valor '}')
        WriteText(dir "\" nome "\bot.ahk", "x := 1")
    }
    WriteText(dir "\sem\bot.ahk", "x := 1")
    byId := Map()
    for b in Discovery.Discover(dir, { minutesSaved: 1, timeoutSec: 1 })
        byId[b["id"]] := b
    AssertEq(byId["ok"]["logo"], "whatsapp-logo.png")
    AssertEq(byId["svg"]["logo"], "Pix_1.SVG")
    for nome in ["sub", "barra", "ext", "num", "vazio", "ponto", "nl", "sem"]
        AssertEq(byId[nome]["logo"], "", "logo recusado: " nome)
}

DiscoverySettings() {
    root := TempDir("set")
    DirCreate(root "\config")
    WriteText(root "\bots\a\bot.ahk", "x := 1")
    cfg := Config.Load(root)
    cat := Catalog(cfg)
    AssertEq(cat.Lookup("a")["minutes_per_item"], 0)
    cat.SaveSettings("a", Map("minutes_per_item", 2.5, "timeout_seconds", 0))
    AssertEq(cat.Lookup("a")["minutes_per_item"], 2.5)
    AssertEq(cat.Lookup("a")["timeout_seconds"], 0)
    AssertTrue(FileExist(root "\config\bot_settings.json"))
    cat2 := Catalog(cfg)
    AssertEq(cat2.Lookup("a")["minutes_per_item"], 2.5, "persistiu")
    AssertEq(cat2.Lookup("zz"), "", "desconhecido")
}

ConfigDefaults() {
    root := TempDir("cfg")
    cfg := Config.Load(root)
    AssertEq(cfg.DefaultMinutesSaved, 0)
    AssertEq(cfg.DefaultTimeoutSec, 3600)
    AssertEq(cfg.DetailRetentionHours, 24)
    AssertEq(cfg.Warning, "")
    WriteText(root "\config\orchestrator.json", '{"minutos_poupados_padrao": 7, "descoberta_intervalo_segundos": 1, "retencao_inbox_dias": 3, "timeout_padrao_segundos": 0, "valor_hora_reais": -5}')
    cfg := Config.Load(root)
    AssertEq(cfg.DefaultMinutesSaved, 7)
    AssertEq(cfg.DiscoveryIntervalSec, 30, "abaixo de 5 volta ao padrao")
    AssertEq(cfg.InboxRetentionDays, 3)
    AssertEq(cfg.DefaultTimeoutSec, 0, "0 = sem limite")
    AssertEq(cfg.HourlyCost, 0)
    WriteText(root "\config\orchestrator.json", '{"porta": "abc"}')
    cfg := Config.Load(root)
    AssertContains(cfg.Warning, "inválido")
    AssertEq(cfg.Port, 8471)
    cfg.HourlyCost := 42.5
    cfg.Save()
    AssertEq(Config.Load(root).HourlyCost, 42.5, "Save e Load")
}
