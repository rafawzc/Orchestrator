#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\..\lib\core\handoff.ahk"

Test("handoff: SafeName aceita nomes comuns e recusa reservados e perigosos", HandoffSafeName)
Test("handoff: WriteAtomic grava sem sobrescrever e respeita o limite", HandoffWrite)
Test("handoff: Move entre pastas sem sobrescrever e Summarize", HandoffMove)
Test("handoff: Prune respeita inbox 7 dias e outras pastas 24 h", HandoffPrune)

HandoffSafeName() {
    for ok in ["relatorio.csv", "Relatório Final (1).xlsx", "a-b_c.txt", "日本.txt"]
        AssertTrue(Handoff.SafeName(ok), "aceitar " ok)
    for bad in ["", ".oculto", "a/b.txt", "..\x", "a\b", "fim.", "fim ", "CON", "con.txt", "NUL.csv", "COM1", "lpt9.x", "a:b", "a*b", "a?b",
            "a<b", "a|b", 'a"b', "aux ", "PRN.tar.gz"]
        AssertFalse(Handoff.SafeName(bad), "recusar <" bad ">")
    AssertTrue(Handoff.SafeName("COM10.txt"), "COM10 nao e reservado")
    AssertFalse(Handoff.SafeName(Format("{:121}", "a")), "mais de 120 caracteres")
}

ToBytes(text) {
    buf := Buffer(StrPut(text, "UTF-8") - 1)
    StrPut(text, buf, "UTF-8")
    return buf
}

HandoffWrite() {
    root := TempDir("hw")
    dirs := Handoff.For(root, "bot1")
    b := ToBytes("conteudo")
    AssertEq(Handoff.WriteAtomic(dirs["inbox"], "a.txt", b, b.Size, 100), "")
    AssertEq(FileRead(dirs["inbox"] "\a.txt"), "conteudo")
    AssertEq(Handoff.WriteAtomic(dirs["inbox"], "a.txt", b, b.Size, 100), "existe", "nunca sobrescreve")
    AssertEq(Handoff.WriteAtomic(dirs["inbox"], "b.txt", b, b.Size, 3), "grande")
    AssertEq(Handoff.WriteAtomic(dirs["inbox"], "../x", b, b.Size, 100), "invalido")
    count := 0
    loop files dirs["inbox"] "\*", "F"
        count += 1
    AssertEq(count, 1, "sem restos .parcial")
    AssertTrue(DirExist(dirs["error"]), "cria as 4 pastas")
    try {
        Handoff.For(root, "..")
        AssertTrue(false, "id invalido devia lancar")
    }
}

HandoffMove() {
    root := TempDir("hm")
    dirs := Handoff.For(root, "bot1")
    WriteText(dirs["error"] "\f.txt", "1")
    AssertEq(Handoff.Move(dirs, "error", "inbox", "f.txt"), "")
    AssertTrue(FileExist(dirs["inbox"] "\f.txt"))
    AssertFalse(FileExist(dirs["error"] "\f.txt"))
    AssertEq(Handoff.Move(dirs, "error", "inbox", "f.txt"), "ausente")
    WriteText(dirs["error"] "\f.txt", "2")
    AssertEq(Handoff.Move(dirs, "error", "inbox", "f.txt"), "existe")
    AssertEq(FileRead(dirs["inbox"] "\f.txt"), "1", "destino intacto")
    AssertEq(Handoff.Move(dirs, "lixo", "inbox", "f.txt"), "invalido")
    AssertEq(Handoff.Move(dirs, "error", "inbox", "..\x"), "invalido")
    sum := Handoff.Summarize(dirs, 50)
    AssertEq(sum.Length, 4)
    AssertEq(sum[1]["folder"], "inbox")
    AssertEq(sum[1]["count"], 1)
    AssertEq(sum[1]["files"][1]["name"], "f.txt")
    AssertEq(sum[4]["count"], 1)
}

HandoffPrune() {
    root := TempDir("hp")
    dirs := Handoff.For(root, "bot1")
    for p in [dirs["inbox"] "\velho.txt", dirs["done"] "\velho.txt", dirs["inbox"] "\.parcial-abc"]
        WriteText(p, "x")
    now := Tempo.Epoch() + 25 * 3600   ; tudo com 25 h
    removed := Handoff.Prune(root, 86400, 7 * 86400, now)
    AssertEq(removed, 2, "done (24 h) e .parcial somem; inbox de 25 h fica")
    AssertTrue(FileExist(dirs["inbox"] "\velho.txt"))
    AssertFalse(FileExist(dirs["done"] "\velho.txt"))
    removed := Handoff.Prune(root, 86400, 7 * 86400, Tempo.Epoch() + 8 * 86400)
    AssertEq(removed, 1, "inbox some depois de 7 dias")
}
