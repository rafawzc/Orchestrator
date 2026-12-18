#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_runner.ahk"
#Include "%A_LineFile%\..\..\lib\core\chains.ahk"
#Include "%A_LineFile%\..\..\lib\core\overview.ahk"

Test("chains: nome unico, validacoes e ids aleatorios", ChainsCrud)
Test("chains: executa em ordem e a saida de um passo e a inbox do proximo", ChainsRunOrder)
Test("chains: para no erro e marca os demais como skipped", ChainsStopOnError)
Test("chains: sem stop_on_error segue depois da falha", ChainsContinueOnError)
Test("chains: passo parado encerra a cadeia (stopped)", ChainsStopped)
Test("chains: nao roda duas vezes a mesma cadeia nem depois de Close", ChainsAlreadyAndClosed)
Test("overview: dias, ganho medido/estimado/misto e insights", OverviewBuild)

NewChains(env) {
    DirCreate(env.root "\config")
    return Chains(env.cfg, env.st, env.runner, env.pub, (id) => env.bots.Has(id))
}

ChainsCrud() {
    env := RunnerEnv()
    env.AddBot("a", "x := 1")
    env.AddBot("b", "x := 1")
    ch := NewChains(env)
    c := ch.Save(Map("name", "Fluxo", "steps", ["a", "b"], "stop_on_error", 1))
    AssertTrue(RegExMatch(c["id"], "^c[0-9a-f]{10}$"), "id aleatorio: " c["id"])
    AssertTrue(c["stop_on_error"] == JSON.true)
    c2 := ch.Save(Map("name", "Outro", "steps", ["a"]))
    AssertTrue(c["id"] != c2["id"])
    for bad in [Map("name", "FLUXO", "steps", ["a"]), Map("name", "fluxo ", "steps", ["b"])] {
        try {
            ch.Save(bad)
            AssertTrue(false, "nome duplicado devia falhar")
        } catch as e {
            AssertEq(e.kind, "duplicate")
        }
    }
    ch.Save(Map("id", c["id"], "name", "Fluxo", "steps", ["b"]))  ; mesmo nome, mesma cadeia: ok
    for bad in [Map("name", "", "steps", ["a"]), Map("name", "x", "steps", []), Map("name", "x", "steps", ["zz"]),
            Map("name", StrReplace(Format("{:81}", ""), " ", "n"), "steps", ["a"])] {
        try {
            ch.Save(bad)
            AssertTrue(false, "devia ser invalida")
        } catch as e {
            AssertEq(e.kind, "invalid")
        }
    }
    try {
        ch.Save(Map("id", "cinexistente", "name", "Z", "steps", ["a"]))
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "not_found")
    }
    ch2 := Chains(env.cfg, env.st, env.runner, env.pub)
    AssertEq(ch2.List().Length, 2, "persistiu em chains.json")
    ch.Delete(c2["id"])
    AssertEq(ch.List().Length, 1)
    env.Close()
}

WaitChain(env, runId, ms := 40000) {
    return WaitFor(() => (r := env.st.ChainRuns("", 5)) && r.Length && r[1]["status"] != "running", ms)
}

ChainsRunOrder() {
    env := RunnerEnv()
    env.AddBot("a", 'FileAppend("ORCH_ITEMS 1``n", "*", "UTF-8-RAW")')
    env.AddBot("b", 'FileAppend("out=" EnvGet("ORCHESTRATOR_OUTPUT_DIR") "``n", "*", "UTF-8-RAW")')
    ch := NewChains(env)
    c := ch.Save(Map("name", "AB", "steps", ["a", "b"], "stop_on_error", 1))
    snap := ch.Run(c["id"])
    AssertEq(snap["status"], "running")
    AssertTrue(RegExMatch(snap["id"], "^r[0-9a-f]{10}$"))
    AssertEq(snap["steps"][1]["status"], "pending")
    AssertTrue(WaitChain(env, snap["id"]), "cadeia terminou")
    cr := env.st.ChainRuns()[1]
    AssertEq(cr["status"], "success")
    AssertEq(cr["steps"][1]["status"], "success")
    AssertEq(cr["steps"][2]["status"], "success")
    AssertTrue(cr["steps"][1]["execution_id"] < cr["steps"][2]["execution_id"])
    AssertContains(env.LogText("a"), "Iniciado")
    AssertContains(env.LogText("b"), "out=")
    AssertContains(env.LogText("a"), "origem: cadeia AB")
    ex := env.st.Execution(cr["steps"][1]["execution_id"])
    AssertEq(ex["chain_run_id"], cr["id"])
    ; a saida do passo 1 aponta para a inbox do bot b
    AssertTrue(DirExist(env.root "\handoff\b\inbox"))
    env.Close()
}

ChainsStopOnError() {
    env := RunnerEnv()
    env.AddBot("a", "ExitApp(2)")
    env.AddBot("b", "x := 1")
    ch := NewChains(env)
    c := ch.Save(Map("name", "AB", "steps", ["a", "b"], "stop_on_error", 1))
    ch.Run(c["id"])
    AssertTrue(WaitChain(env, ""))
    cr := env.st.ChainRuns()[1]
    AssertEq(cr["status"], "failed")
    AssertEq(cr["steps"][1]["status"], "failed")
    AssertEq(cr["steps"][2]["status"], "skipped")
    AssertContains(cr["error"], "a terminou com failed")
    env.Close()
}

ChainsContinueOnError() {
    env := RunnerEnv()
    env.AddBot("a", "ExitApp(2)")
    env.AddBot("b", "x := 1")
    ch := NewChains(env)
    c := ch.Save(Map("name", "AB", "steps", ["a", "b"], "stop_on_error", 0))
    ch.Run(c["id"])
    AssertTrue(WaitChain(env, ""))
    cr := env.st.ChainRuns()[1]
    AssertEq(cr["status"], "failed")
    AssertEq(cr["steps"][2]["status"], "success", "seguiu depois da falha")
    env.Close()
}

ChainsStopped() {
    env := RunnerEnv()
    env.AddBot("a", "Sleep(60000)")
    env.AddBot("b", "x := 1")
    ch := NewChains(env)
    c := ch.Save(Map("name", "AB", "steps", ["a", "b"], "stop_on_error", 0))
    ch.Run(c["id"])
    AssertTrue(WaitFor(() => env.runner.runs.Has("a"), 5000))
    Sleep(400)
    env.runner.Stop("a")
    AssertTrue(WaitChain(env, "", 20000))
    cr := env.st.ChainRuns()[1]
    AssertEq(cr["status"], "stopped")
    AssertEq(cr["steps"][2]["status"], "skipped", "stopped encerra a cadeia mesmo sem stop_on_error")
    env.Close()
}

ChainsAlreadyAndClosed() {
    env := RunnerEnv()
    env.AddBot("a", "Sleep(60000)")
    ch := NewChains(env)
    c := ch.Save(Map("name", "A", "steps", ["a"]))
    ch.Run(c["id"])
    try {
        ch.Run(c["id"])
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "already")
    }
    try {
        ch.Run("cnao")
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "not_found")
    }
    ch.Close()
    ch.Delete(c["id"])
    c := ch.Save(Map("name", "B", "steps", ["a"]))
    try {
        ch.Run(c["id"])
        AssertTrue(false)
    } catch as e {
        AssertEq(e.kind, "closed")
    }
    env.Close()
}

OverviewBuild() {
    now := Tempo.Epoch()
    today := Tempo.DayKey(now)
    yesterday := Tempo.DayKey(now, -1)
    z := DayStat.Zero
    s1 := DayStat.Zero()
    s1["runs"] := 3
    s1["success"] := 1
    s1["failed"] := 2
    s1["items"] := 10
    s1["minutes_measured"] := 20.0
    s1["runtime_ms"] := 3000
    s2 := DayStat.Zero()
    s2["runs"] := 2
    s2["success"] := 2
    s2["minutes_estimated"] := 10.0
    stats := Map(today, Map("a", s1), yesterday, Map("a", s2, "b", s2))
    bots := [Map("id", "a", "name", "Alfa", "minutes_per_item", 2, "minutes_saved", 0),
        Map("id", "b", "name", "Beta", "minutes_per_item", 0, "minutes_saved", 5),
        Map("id", "c", "name", "Gama", "minutes_per_item", 0, "minutes_saved", 0)]
    ov := Overview.Build(stats, bots, 7, 30, now)
    AssertEq(ov["days"].Length, 7)
    AssertEq(ov["days"][7]["day"], today)
    AssertEq(ov["days"][6]["runs"], 4)
    AssertEq(ov["today"]["runs"], 3)
    AssertEq(ov["week"]["runs"], 7)
    AssertEq(ov["gain_mode"], "misto")
    AssertEq(ov["previous_avg"]["runs"], 4 // 6)
    AssertEq(ov["hourly_cost"], 30)
    AssertEq(ov["bots"].Length, 3)
    AssertEq(ov["bots"][1]["id"], "a", "ordenado por ganho")
    AssertEq(ov["bots"][1]["gain_mode"], "misto")
    AssertEq(ov["bots"][1]["trend"].Length, 7)
    AssertEq(ov["bots"][3]["id"], "c")
    AssertEq(ov["bots"][3]["gain_mode"], "")
    ins := ""
    for i in ov["insights"]
        ins .= i "`n"
    AssertContains(ins, "Alfa falhou 2 vezes hoje.")
    AssertContains(ins, "1 bot(s) sem ganho configurado")
    AssertContains(ins, "1 bot(s) usam ganho estimado")
    ov1 := Overview.Build(Map(), [], 1, 0, now)
    AssertEq(ov1["days"].Length, 1)
    AssertEq(ov1["gain_mode"], "")
}
