#Requires AutoHotkey v2.0
#Warn All, StdOut
#SingleInstance Off
; Roda todos os testes. Uso: AutoHotkey64.exe /ErrorStdOut run_tests.ahk [filtro]
; Nao carrega o WebView2. O codigo de saida e o numero de falhas.

#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_redact.ahk"
#Include "%A_LineFile%\..\test_store.ahk"
#Include "%A_LineFile%\..\test_discovery.ahk"
#Include "%A_LineFile%\..\test_handoff.ahk"
#Include "%A_LineFile%\..\test_runner.ahk"
#Include "%A_LineFile%\..\test_chains.ahk"
#Include "%A_LineFile%\..\test_router.ahk"
#Include "%A_LineFile%\..\test_bridge.ahk"
#Include "%A_LineFile%\..\test_panel_schema.ahk"
#Include "%A_LineFile%\..\test_hardening.ahk"
#Include "%A_LineFile%\..\test_panel.ahk"
#Include "%A_LineFile%\..\test_commands.ahk"
#Include "%A_LineFile%\..\test_bot_config.ahk"
#Include "%A_LineFile%\..\test_sdk.ahk"
#Include "%A_LineFile%\..\test_update.ahk"

ExitApp(RunAllTests())
