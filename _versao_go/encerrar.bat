@echo off
setlocal
cd /d "%~dp0"
rem Le a porta e o token da sessao gravados pelo orquestrador em data\.
rem O formato e validado com findstr direto no arquivo (nada do conteudo passa pelo cmd antes):
rem porta com 1 a 5 digitos e token com exatamente 64 caracteres hexadecimais.
set "PORT="
set "TOKEN="
set "HEX16=[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]"
if not exist "data\session.port" goto portdone
findstr /R /X "[0-9] [0-9][0-9] [0-9][0-9][0-9] [0-9][0-9][0-9][0-9] [0-9][0-9][0-9][0-9][0-9]" "data\session.port" >nul 2>&1
if errorlevel 1 goto portdone
set /p PORT=<"data\session.port"
:portdone
if not exist "data\session.token" goto tokendone
findstr /R /X "%HEX16%%HEX16%%HEX16%%HEX16%" "data\session.token" >nul 2>&1
if errorlevel 1 goto tokendone
set /p TOKEN=<"data\session.token"
:tokendone
if not defined PORT set "PORT=8471"
echo Pedindo encerramento do Orquestrador...
if defined TOKEN (
    curl.exe -s -f -X POST -H "X-Orch: 1" -H "Authorization: Bearer %TOKEN%" http://127.0.0.1:%PORT%/api/shutdown >nul 2>&1
    if not errorlevel 1 (
        echo Encerrado.
        exit /b 0
    )
)
echo Encerramento elegante falhou; forcando...
taskkill /IM orchestrator.exe
exit /b %errorlevel%
