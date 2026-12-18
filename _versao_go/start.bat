@echo off
setlocal
cd /d "%~dp0"
if not exist "orchestrator.exe" (
    echo [ERRO] orchestrator.exe nao encontrado em %CD%
    echo Copie o orchestrator.exe para esta pasta e tente de novo.
    pause
    exit /b 1
)
echo Iniciando o Orquestrador...
start "" "orchestrator.exe"
exit /b 0
