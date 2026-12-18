' Encerrar Orchestrator.vbs
' O encerramento oficial e pela bandeja do Windows: nao ha forma segura de
' fechar o app daqui sem console (matar o processo pularia a confirmacao e o
' encerramento limpo dos bots).
Option Explicit
MsgBox "Para encerrar o Orchestrator:" & vbCrLf & vbCrLf & _
       "1) Procure o ícone do Orchestrator na bandeja do Windows (canto inferior direito, perto do relógio; pode estar na seta ""^"")." & vbCrLf & _
       "2) Clique com o botão direito no ícone." & vbCrLf & _
       "3) Escolha ""Encerrar""." & vbCrLf & vbCrLf & _
       "Fechar a janela no X apenas a esconde na bandeja: os bots continuam rodando.", _
       64, "Orchestrator — como encerrar"
