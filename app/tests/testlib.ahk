#Requires AutoHotkey v2.0
; Mini-framework de testes: registra casos com Test() e roda tudo com RunAllTests().
; Saida em stdout; RunAllTests() devolve o numero de falhas.

class TestState {
    static Cases := []
    static Failures := 0
    static Asserts := 0
    static Passed := 0
    static CurrentFailed := false
    static TempRoots := []
}

Say(text) {
    FileAppend(text "`n", "*", "UTF-8")
}

Test(name, fn) {
    TestState.Cases.Push({ name: name, fn: fn })
}

Fail(msg) {
    TestState.Failures += 1
    TestState.CurrentFailed := true
    Say("    FALHOU: " msg)
}

AssertEq(actual, expected, msg := "") {
    TestState.Asserts += 1
    if (Type(actual) != Type(expected) && IsNumber(actual) && IsNumber(expected)) {
        if (actual + 0 = expected + 0)
            return
    } else if (actual == expected) {
        return
    }
    Fail((msg ? msg ": " : "") "obtido <" Show(actual) "> esperado <" Show(expected) ">")
}

AssertTrue(cond, msg := "") {
    TestState.Asserts += 1
    if !cond
        Fail((msg ? msg ": " : "") "condicao falsa")
}

AssertFalse(cond, msg := "") {
    TestState.Asserts += 1
    if cond
        Fail((msg ? msg ": " : "") "condicao verdadeira")
}

AssertContains(haystack, needle, msg := "") {
    TestState.Asserts += 1
    if !InStr(haystack, needle)
        Fail((msg ? msg ": " : "") "<" Show(haystack) "> nao contem <" needle ">")
}

AssertNotContains(haystack, needle, msg := "") {
    TestState.Asserts += 1
    if InStr(haystack, needle)
        Fail((msg ? msg ": " : "") "<" Show(haystack) "> contem <" needle ">")
}

Show(v) {
    if IsObject(v)
        return Type(v)
    return String(v)
}

; Pasta temporaria exclusiva; apagada no fim da execucao.
TempDir(label := "t") {
    path := A_Temp "\orch_test_" label "_" A_TickCount "_" Random(1000, 9999)
    DirCreate(path)
    TestState.TempRoots.Push(path)
    return path
}

WriteText(path, text) {
    SplitPath(path, , &dir)
    if (dir != "" && !DirExist(dir))
        DirCreate(dir)
    f := FileOpen(path, "w", "UTF-8-RAW")
    f.Write(text)
    f.Close()
}

RunAllTests() {
    for c in TestState.Cases {
        Critical "Off"
        TestState.CurrentFailed := false
        Say("- " c.name)
        try {
            (c.fn)()
        } catch as e {
            Fail("excecao: " e.Message " (" e.What ", linha " e.Line ", " e.File ")")
        }
        if !TestState.CurrentFailed
            TestState.Passed += 1
    }
    for p in TestState.TempRoots {
        try DirDelete(p, true)
    }
    Say("")
    Say(Format("{} casos, {} aprovados, {} falhas, {} asserts", TestState.Cases.Length, TestState.Passed, TestState.Failures, TestState.Asserts))
    return TestState.Failures
}
