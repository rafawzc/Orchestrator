#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_router.ahk"
#Include "%A_LineFile%\..\..\lib\core\bridge.ahk"

Test("bridge: req vira res com o mesmo id e status do roteador", BridgeReqRes)
Test("bridge: logs em lote de ate 200 e eventos mantem a ordem", BridgeBatching)
Test("bridge: mensagens invalidas sao ignoradas e aceita texto JSON dentro de texto", BridgeInvalid)

class BridgeEnv extends RouterEnv {
    __New() {
        super.__New()
        this.sent := []
        this.bridge := Bridge(this.router, (t) => this.sent.Push(JSON.parse(t)))
        this.ctx.pub := this.bridge
    }
}

BridgeReqRes() {
    env := BridgeEnv()
    env.bridge.OnRaw('{"kind":"req","id":7,"method":"GET","path":"/api/overview","query":{"days":3},"body":null}')
    AssertEq(env.sent.Length, 1)
    r := env.sent[1]
    AssertEq(r["kind"], "res")
    AssertEq(r["id"], 7)
    AssertEq(r["status"], 200)
    AssertEq(r["body"]["days"].Length, 3)
    env.bridge.OnRaw('{"kind":"req","id":8,"method":"GET","path":"/api/overview","query":{"days":99}}')
    AssertEq(env.sent[2]["status"], 400)
    AssertEq(env.sent[2]["body"]["error"], "Parâmetro days deve ser de 1 a 7.")
    env.Close()
}

BridgeBatching() {
    env := BridgeEnv()
    loop 250
        env.bridge.Publish("log", Map("id", A_Index, "message", "m" A_Index))
    AssertEq(env.sent.Length, 1, "ao chegar em 200 manda um lote")
    AssertEq(env.sent[1]["type"], "logs")
    AssertEq(env.sent[1]["data"].Length, 200)
    AssertTrue(WaitFor(() => env.sent.Length = 2, 2000), "o resto sai em ~300 ms")
    AssertEq(env.sent[2]["data"].Length, 50)
    env.bridge.Publish("log", Map("id", 251, "message", "a"))
    env.bridge.Publish("execution", Map("id", 1))
    AssertEq(env.sent[3]["type"], "logs", "logs pendentes antes do evento")
    AssertEq(env.sent[4]["type"], "execution")
    AssertEq(env.sent[4]["kind"], "event")
    env.Close()
}

BridgeInvalid() {
    env := BridgeEnv()
    env.bridge.OnRaw("isto nao e json")
    env.bridge.OnRaw('{"kind":"outro"}')
    env.bridge.OnRaw('{"kind":"req","method":"GET","path":"/api/system"}')
    AssertEq(env.sent.Length, 0)
    env.bridge.OnRaw('"{\"kind\":\"req\",\"id\":1,\"method\":\"GET\",\"path\":\"/api/alerts\"}"')
    AssertEq(env.sent.Length, 1)
    AssertEq(env.sent[1]["status"], 200)
    env.bridge.OnRaw('{"kind":"req","id":2,"method":5,"path":"/api/alerts"}')
    AssertEq(env.sent[2]["status"], 400)
    env.Close()
}
