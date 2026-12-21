' Abrir Orchestrator.vbs
' Ponto de entrada: abre o Orchestrator com duplo clique, sem janela de console.
' Se o AutoHotkey v2 nao estiver instalado, guia a instalacao (so usuario atual).
' Antes de abrir, roda app\atualizar.ahk: se houver versao nova no GitHub, pergunta e atualiza.
' Modo de teste: wscript/cscript "Abrir Orchestrator.vbs" /check
Option Explicit

Const TITULO_INSTALACAO = "Orchestrator — instalação necessária"
Const TITULO_ERRO = "Orchestrator"
Const MB_OKCANCEL_INFO = 65   ' botoes OK/Cancelar + icone de informacao
Const MB_ICONE_INFO = 64
Const MB_ICONE_ERRO = 16

Dim fso, shell, pastaRaiz, scriptApp, scriptAtualizar, modoCheck
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

' Pasta deste script (funciona em qualquer local, inclusive com espacos)
pastaRaiz = fso.GetParentFolderName(WScript.ScriptFullName)
scriptApp = pastaRaiz & "\app\Orchestrator.ahk"
scriptAtualizar = pastaRaiz & "\app\atualizar.ahk"

modoCheck = False
If WScript.Arguments.Count > 0 Then
    If LCase(WScript.Arguments(0)) = "/check" Then modoCheck = True
End If

Principal

Sub Principal()
    Dim ahk
    ahk = LocalizarAhk()

    If modoCheck Then
        If ahk = "" Then
            WScript.Echo "AHK nao encontrado"
        Else
            WScript.Echo ahk
        End If
        WScript.Quit 0
    End If

    If ahk = "" Then
        ahk = InstalarAhk()
        If ahk = "" Then WScript.Quit 1
    End If

    VerificarAtualizacao ahk
    AbrirOrchestrator ahk
End Sub

' Roda o atualizador e espera; qualquer falha dele nao impede abrir o app.
Sub VerificarAtualizacao(ahk)
    If Not fso.FileExists(scriptAtualizar) Then Exit Sub
    On Error Resume Next
    shell.Run """" & ahk & """ """ & scriptAtualizar & """", 1, True
    Err.Clear
    On Error GoTo 0
End Sub

' Le o valor do registro; devolve "" se a chave nao existir
Function LerRegistro(chave)
    On Error Resume Next
    Dim valor
    valor = ""
    valor = shell.RegRead(chave)
    If Err.Number <> 0 Then valor = ""
    Err.Clear
    On Error GoTo 0
    LerRegistro = valor
End Function

' Procura o AutoHotkey v2 (usuario atual primeiro, depois maquina).
' Devolve o caminho do executavel ou "" se nao achou.
Function LocalizarAhk()
    Dim chaves, i, dir, nomes, j, caminho
    chaves = Array("HKCU\SOFTWARE\AutoHotkey\InstallDir", "HKLM\SOFTWARE\AutoHotkey\InstallDir")
    nomes = Array("AutoHotkey64.exe", "AutoHotkey32.exe")
    LocalizarAhk = ""
    For i = 0 To UBound(chaves)
        dir = LerRegistro(chaves(i))
        If dir <> "" Then
            If Right(dir, 1) = "\" Then dir = Left(dir, Len(dir) - 1)
            For j = 0 To UBound(nomes)
                caminho = dir & "\v2\" & nomes(j)
                If fso.FileExists(caminho) Then
                    LocalizarAhk = caminho
                    Exit Function
                End If
            Next
        End If
    Next
End Function

' Primeiro arquivo AutoHotkey_*_setup.exe da pasta tools\ahk, ou ""
Function LocalizarInstalador()
    Dim pasta, arq, nome
    LocalizarInstalador = ""
    pasta = pastaRaiz & "\tools\ahk"
    If Not fso.FolderExists(pasta) Then Exit Function
    For Each arq In fso.GetFolder(pasta).Files
        nome = LCase(arq.Name)
        If Left(nome, 11) = "autohotkey_" And Right(nome, 10) = "_setup.exe" Then
            LocalizarInstalador = arq.Path
            Exit Function
        End If
    Next
End Function

' Guia a instalacao; devolve o caminho do AHK instalado ou "" se nao deu certo
Function InstalarAhk()
    Dim instalador, resp, msg, ahk
    InstalarAhk = ""

    instalador = LocalizarInstalador()
    If instalador = "" Then
        MsgBox "O AutoHotkey v2 não está instalado e o instalador não foi encontrado em:" & vbCrLf & _
               pastaRaiz & "\tools\ahk" & vbCrLf & vbCrLf & _
               "Confira se a pasta do Orchestrator foi copiada por inteiro e tente de novo.", _
               MB_ICONE_ERRO, TITULO_ERRO
        Exit Function
    End If

    msg = "O Orchestrator precisa do AutoHotkey v2, que ainda não está instalado neste computador." & vbCrLf & vbCrLf & _
          "1) Na próxima janela, escolha instalar APENAS PARA O USUÁRIO ATUAL (Current user) — não precisa de administrador." & vbCrLf & _
          "2) Mantenha as opções padrão e conclua." & vbCrLf & _
          "3) O Orchestrator abre sozinho em seguida."
    resp = MsgBox(msg, MB_OKCANCEL_INFO, TITULO_INSTALACAO)
    If resp <> vbOK Then Exit Function

    On Error Resume Next
    shell.Run """" & instalador & """", 1, True   ' espera o instalador terminar
    If Err.Number <> 0 Then
        Err.Clear
        On Error GoTo 0
        MsgBox "Não foi possível abrir o instalador do AutoHotkey." & vbCrLf & vbCrLf & _
               "Abra manualmente o arquivo:" & vbCrLf & instalador, MB_ICONE_ERRO, TITULO_ERRO
        Exit Function
    End If
    On Error GoTo 0

    ahk = LocalizarAhk()
    If ahk = "" Then
        MsgBox "A instalação do AutoHotkey v2 não foi concluída." & vbCrLf & vbCrLf & _
               "Dê um duplo clique em ""Abrir Orchestrator.vbs"" para tentar de novo." & vbCrLf & _
               "Na janela do instalador, escolha ""Current user"" (usuário atual)." & vbCrLf & _
               "Se aparecer pedido de administrador, cancele e escolha Current user.", _
               MB_ICONE_INFO, TITULO_ERRO
    End If
    InstalarAhk = ahk
End Function

Sub AbrirOrchestrator(ahk)
    If Not fso.FileExists(scriptApp) Then
        MsgBox "Não encontrei o arquivo do Orchestrator:" & vbCrLf & scriptApp & vbCrLf & vbCrLf & _
               "Confira se a pasta foi copiada por inteiro.", MB_ICONE_ERRO, TITULO_ERRO
        Exit Sub
    End If
    On Error Resume Next
    shell.Run """" & ahk & """ """ & scriptApp & """", 1, False
    If Err.Number <> 0 Then
        MsgBox "Não foi possível abrir o Orchestrator." & vbCrLf & _
               "Tente de novo; se continuar, avise o suporte.", MB_ICONE_ERRO, TITULO_ERRO
    End If
End Sub
