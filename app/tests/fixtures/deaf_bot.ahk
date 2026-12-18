#Requires AutoHotkey v2.0
; Bot de teste (protocolo 2) que nunca le o stdin.
FileAppend('ORCH_UI {"op":"status","state":"idle"}`n', "*", "UTF-8-RAW")
Sleep(120000)
