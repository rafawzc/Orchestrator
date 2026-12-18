@echo off
rem Gera ..\orchestrator.exe (requer Go instalado).
setlocal
cd /d "%~dp0"
if "%VERSION%"=="" set VERSION=2.0.0
set GOOS=windows
set GOARCH=amd64
set CGO_ENABLED=0
go build -trimpath -ldflags "-s -w -H windowsgui -X main.version=%VERSION%" -o ..\orchestrator.exe .\cmd\orchestrator
if errorlevel 1 (
  echo Falha no build.
  exit /b 1
)
echo Gerado: %~dp0..\orchestrator.exe
