#Requires AutoHotkey v2.0
#Include "%A_LineFile%\..\testlib.ahk"
#Include "%A_LineFile%\..\test_router.ahk"
#Include "%A_LineFile%\..\..\lib\core\panel_schema.ahk"

Test("panel_schema: bot.json sem blocos e blocos minimos validos", PanelSchemaMinimal)
Test("panel_schema: esquema completo valido e normalizado", PanelSchemaFull)
Test("panel_schema: secoes validas", PanelSchemaSections)
Test("panel_schema: casos invalidos (tabela)", PanelSchemaInvalid)
Test("panel_schema: limites de quantidade", PanelSchemaCounts)
Test("panel_schema: tipos que nao sao objeto e blocos independentes", PanelSchemaBlocks)
Test("panel_schema: \z nas regex, numeros nao finitos e defaults de texto", PanelSchemaHardening)
Test("panel_schema: erro nao ecoa conteudo do arquivo e e curto", PanelSchemaNoEcho)
Test("discovery: protocolo, ui e ui_error do bot.json", PanelDiscovery)
Test("router: GET /api/bots traz protocol, ui, ui_error, has_settings, config_missing, panel_open", PanelRouterView)
Test("chains: bot com ui nao entra em cadeia (422 em criar, editar e rodar)", PanelChains)

; Esquema base com ui e settings completos. Os casos invalidos mudam um trecho dele.
PanelBase() {
    return '
    (LTrim Join
    {"ui":{"idle_timeout_minutes":60,
    "actions":[
    {"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"],"confirm":"Iniciar?",
    "fields":[{"id":"data","type":"date","label":"Data","default":"today","required":true}]},
    {"id":"pausar","label":"Pausar","when":["running"]}],
    "toolbar":["iniciar","pausar"],
    "widgets":[
    {"id":"estado","type":"status"},
    {"id":"resumo","type":"stats","items":[{"id":"total","label":"Total","tone":"ok","format":"number"}]},
    {"id":"progresso","type":"progress","label":"Progresso"},
    {"id":"dica","type":"text","label":"Dica","tone":"info"},
    {"id":"botoes","type":"actions","label":"Botoes","actions":["pausar"]},
    {"id":"fila","type":"table","label":"Fila","key":"ficha","max_rows":100,"filter":true,"columns":[
    {"id":"ficha","label":"Ficha"},
    {"id":"status","label":"Status","width":110,"format":"text","tones":{"ok":"ok"}}]},
    {"id":"mensagem","type":"message_editor","label":"Mensagem","max_length":4000,"hint":"Dica"},
    {"id":"log","type":"log","max_lines":100,"filter":true}],
    "results":{"label":"Ver resultados","copy_header_default":true},
    "guide":{"label":"Manual","intro":"Para que serve.","sections":[{"title":"Antes","steps":["Abra o Chrome.","Entre no site."]}]}},
    "settings":{"groups":[{"label":"Geral","fields":["cc"]}],"fields":[
    {"id":"cc","type":"text","label":"Cc","max_length":100},
    {"id":"modo","type":"select","label":"Modo","default":"a","options":[{"value":"a","label":"A"},{"value":"b","label":"B"}],
    "confirm_on":{"equals":"b","message":"Certeza?"}},
    {"id":"senha","type":"secret","label":"Senha","required":true}]}}
    )'
}

; Substitui um trecho do JSON; falha o teste se o trecho nao existir (erro de digitacao no caso).
Mut(text, from, to) {
    if !InStr(text, from)
        Fail("trecho de mutacao nao encontrado: " from)
    return StrReplace(text, from, to, , , 1)
}

Chk(text) => PanelSchema.Check(JSON.parse(text, true))

Rep(n, fmt) {
    out := ""
    loop n
        out .= (A_Index > 1 ? "," : "") StrReplace(fmt, "#", A_Index)
    return out
}

PanelSchemaMinimal() {
    r := PanelSchema.Check(Map())
    AssertEq(r["ui"], "")
    AssertEq(r["settings"], "")
    AssertEq(r["error"], "")
    r := Chk('{"ui":{"actions":[{"id":"iniciar","label":"Iniciar"}],"widgets":[{"id":"estado","type":"status"}]}}')
    AssertEq(r["error"], "")
    AssertTrue(IsObject(r["ui"]), "ui valida")
    AssertEq(r["settings"], "")
    ui := r["ui"]
    AssertEq(ui["idle_timeout_minutes"], 120, "padrao")
    a := ui["actions"][1]
    AssertEq(a["style"], "default")
    AssertEq(a["when"].Length, 5, "padrao: todos menos starting e stopping")
    AssertTrue(a["inline"] == JSON.false)
    AssertEq(a["fields"].Length, 0)
    AssertEq(ui["toolbar"].Length, 0)
    AssertFalse(ui.Has("results"))
    r := Chk('{"settings":{"fields":[{"id":"a","type":"checkbox","label":"A","default":true}]}}')
    AssertEq(r["error"], "")
    AssertEq(r["ui"], "")
    AssertTrue(IsObject(r["settings"]))
}

PanelSchemaFull() {
    r := Chk(PanelBase())
    AssertEq(r["error"], "")
    ui := r["ui"]
    AssertEq(ui["idle_timeout_minutes"], 60)
    AssertEq(ui["actions"][1]["style"], "primary")
    AssertEq(ui["actions"][1]["fields"][1]["default"], "today")
    AssertTrue(ui["actions"][1]["fields"][1]["required"] == JSON.true)
    AssertEq(ui["widgets"].Length, 8)
    table := ui["widgets"][6]
    AssertEq(table["max_rows"], 100)
    AssertEq(table["columns"][2]["tones"]["ok"], "ok")
    AssertEq(ui["widgets"][8]["max_lines"], 100)
    AssertTrue(ui["results"]["copy_header_default"] == JSON.true)
    AssertEq(ui["guide"]["label"], "Manual")
    AssertEq(ui["guide"]["intro"], "Para que serve.")
    AssertEq(ui["guide"]["sections"][1]["title"], "Antes")
    AssertEq(ui["guide"]["sections"][1]["steps"][2], "Entre no site.")
    g := Chk('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"e","type":"status"}],"guide":{"sections":[{"title":"T","steps":["P"]}]}}}')
    AssertEq(g["error"], "")
    AssertEq(g["ui"]["guide"]["label"], "Como usar", "padrao do guide")
    AssertFalse(g["ui"]["guide"].Has("intro"))
    st := r["settings"]
    AssertEq(st["fields"].Length, 3)
    AssertEq(st["fields"][1]["max_length"], 100)
    AssertEq(st["fields"][3]["max_length"], 200, "padrao do secret")
    AssertEq(st["groups"][1]["fields"][1], "cc")
    ; padroes de widgets
    r := Chk('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"t","type":"table","label":"T","key":"k","columns":[{"id":"k","label":"K"}]},{"id":"l","type":"log"},{"id":"m","type":"message_editor","label":"M"}]}}')
    AssertEq(r["error"], "")
    AssertEq(r["ui"]["widgets"][1]["max_rows"], 1000)
    AssertEq(r["ui"]["widgets"][2]["max_lines"], 300)
    AssertEq(r["ui"]["widgets"][3]["max_length"], 5000)
    AssertEq(r["ui"]["widgets"][3]["button_label"], "Editar mensagem")
    ; todos os tipos de campo
    r := Chk('
    (LTrim Join
    {"settings":{"fields":[
    {"id":"t","type":"text","label":"T","help":"ajuda","default":"x"},
    {"id":"ta","type":"textarea","label":"TA","rows":4,"max_length":20000},
    {"id":"n","type":"number","label":"N","min":1,"max":10,"integer":true,"default":5},
    {"id":"s","type":"select","label":"S","options":[{"value":"v","label":"V"}],"default":"v"},
    {"id":"c","type":"checkbox","label":"C","enabled_if":{"field":"t","equals":"x"}},
    {"id":"d","type":"date","label":"D","min_date":"2020-01-01","max_date":"today","default":"2026-12-18"},
    {"id":"p","type":"secret","label":"P"}]}}
    )')
    AssertEq(r["error"], "")
    AssertEq(r["settings"]["fields"].Length, 7)
    r := Chk('{"ui":{"actions":[{"id":"a","label":"A","fields":[{"id":"f","type":"file","label":"F","accept":[".csv",".xlsx"]}]}],"widgets":[{"id":"e","type":"status"}]}}')
    AssertEq(r["error"], "")
}

PanelSchemaSections() {
    sec := ',"sections":[{"id":"a","label":"A","widgets":["estado","resumo","progresso","dica"]},{"id":"b","label":"B","widgets":["botoes","fila","mensagem","log"]}]'
    ok := Mut(PanelBase(), ',"results"', sec ',"results"')
    r := Chk(ok)
    AssertEq(r["error"], "")
    AssertEq(r["ui"]["sections"].Length, 2)
    bad := [
        ["estado em duas secoes", Mut(ok, '{"id":"b","label":"B","widgets":["botoes","fila","mensagem","log"]}', '{"id":"b","label":"B","widgets":["botoes","fila","mensagem","log"]},{"id":"c","label":"C","widgets":["estado"]}'), "ui.sections[3]"],
        ["widget em duas secoes", Mut(ok, '"widgets":["botoes"', '"widgets":["estado","botoes"'), "ui.sections"],
        ["widget fora das secoes", Mut(ok, ',"log"]}]', ']}]'), "ui.sections"],
        ["widget inexistente", Mut(ok, '"dica"]', '"nada"]'), "ui.sections[1].widgets[4]"],
        ["id repetido", Mut(ok, '{"id":"b","label":"B"', '{"id":"a","label":"B"'), "ui.sections[2].id"],
    ]
    for c in bad
        ExpectUiError(c[2], c[3], c[1])
    one := Mut(PanelBase(), ',"results"', ',"sections":[{"id":"a","label":"A","widgets":["estado","resumo","progresso","dica","botoes","fila","mensagem","log"]}],"results"')
    ExpectUiError(one, "ui.sections", "menos de 2 secoes")
}

ExpectUiError(json, fragment, label) {
    r := Chk(json)
    AssertEq(r["ui"], "", label ": ui descartada")
    AssertContains(r["error"], fragment, label)
}

ExpectSettingsError(json, fragment, label) {
    r := Chk(json)
    AssertEq(r["settings"], "", label ": settings descartado")
    AssertContains(r["error"], fragment, label)
}

PanelSchemaInvalid() {
    b := PanelBase()
    long31 := "123456789012345678901234567890X"
    ui := [
        ["chave desconhecida", Mut(b, '"idle_timeout_minutes":60', '"idle_timeout_minutes":60,"css":"x"'), "ui"],
        ["idle 4", Mut(b, ':60,', ':4,'), "ui.idle_timeout_minutes"],
        ["idle 1441", Mut(b, ':60,', ':1441,'), "ui.idle_timeout_minutes"],
        ["idle texto", Mut(b, ':60,', ':"60",'), "ui.idle_timeout_minutes"],
        ["idle decimal", Mut(b, ':60,', ':60.5,'), "ui.idle_timeout_minutes"],
        ["sem actions", Mut(b, '"actions":[', '"acoes":['), "ui"],
        ["id maiusculo", Mut(b, '"id":"iniciar","label"', '"id":"Iniciar","label"'), "ui.actions[1].id"],
        ["id com ponto", Mut(b, '"id":"pausar"', '"id":"a.b"'), "ui.actions[2].id"],
        ["id numerico", Mut(b, '"id":"pausar"', '"id":9'), "ui.actions[2].id"],
        ["id longo", Mut(b, '"id":"pausar"', '"id":"a' Format("{:40}", "") '"'), "ui.actions[2].id"],
        ["label 31", Mut(b, '"label":"Pausar"', '"label":"' long31 '"'), "ui.actions[2].label"],
        ["label vazio", Mut(b, '"label":"Pausar"', '"label":""'), "ui.actions[2].label"],
        ["label numero", Mut(b, '"label":"Pausar"', '"label":5'), "ui.actions[2].label"],
        ["label html", Mut(b, '"label":"Pausar"', '"label":"<b>Pausar</b>"'), "ui.actions[2].label"],
        ["label controle", Mut(b, '"label":"Pausar"', '"label":"a\u0001b"'), "ui.actions[2].label"],
        ["style invalido", Mut(b, '"primary"', '"huge"'), "ui.actions[1].style"],
        ["when invalido", Mut(b, '["idle","done"]', '["voando"]'), "ui.actions[1].when"],
        ["when vazio", Mut(b, '["idle","done"]', '[]'), "ui.actions[1].when"],
        ["confirm longo", Mut(b, '"confirm":"Iniciar?"', '"confirm":"' Format("{:301}", "") 'x"'), "ui.actions[1].confirm"],
        ["inline texto", Mut(b, '"label":"Pausar",', '"label":"Pausar","inline":"sim",'), "ui.actions[2].inline"],
        ["acao repetida", Mut(b, '"id":"pausar"', '"id":"iniciar"'), "ui.actions[2].id"],
        ["campo regex", Mut(b, '"required":true}', '"required":true,"pattern":"(a+)+"}'), "ui.actions[1].fields[1]"],
        ["campo secret em acao", Mut(b, '"type":"date","label":"Data","default":"today"', '"type":"secret","label":"Data"'), "ui.actions[1].fields[1].type"],
        ["campo tipo html", Mut(b, '"type":"date"', '"type":"html"'), "ui.actions[1].fields[1].type"],
        ["campo confirm_on em acao", Mut(b, '"required":true}', '"required":true,"confirm_on":{"equals":1,"message":"x"}}'), "ui.actions[1].fields[1]"],
        ["required inteiro", Mut(b, '"required":true}', '"required":1}'), "ui.actions[1].fields[1].required"],
        ["required texto", Mut(b, '"required":true}', '"required":"true"}'), "ui.actions[1].fields[1].required"],
        ["max_length em date", Mut(b, '"default":"today"', '"default":"today","max_length":10'), "ui.actions[1].fields[1]"],
        ["data invalida", Mut(b, '"default":"today"', '"default":"2026-02-30"'), "ui.actions[1].fields[1].default"],
        ["data formato", Mut(b, '"default":"today"', '"default":"18/12/2026"'), "ui.actions[1].fields[1].default"],
        ["min_date maior que max_date", Mut(b, '"default":"today"', '"min_date":"2026-12-31","max_date":"2026-01-01"'), "ui.actions[1].fields[1]"],
        ["toolbar desconhecida", Mut(b, '["iniciar","pausar"]', '["iniciar","nada"]'), "ui.toolbar[2]"],
        ["toolbar repetida", Mut(b, '["iniciar","pausar"]', '["iniciar","iniciar"]'), "ui.toolbar[2]"],
        ["toolbar nao lista", Mut(b, '["iniciar","pausar"]', '"iniciar"'), "ui.toolbar"],
        ["widget tipo desconhecido", Mut(b, '"type":"progress"', '"type":"iframe"'), "ui.widgets[3].type"],
        ["widget chave desconhecida", Mut(b, '"type":"status"', '"type":"status","onclick":"x"'), "ui.widgets[1]"],
        ["dois status", Mut(b, '{"id":"progresso","type":"progress"', '{"id":"e2","type":"status"},{"id":"progresso","type":"progress"'), "ui.widgets[3]"],
        ["dois log", Mut(b, '{"id":"mensagem"', '{"id":"l2","type":"log"},{"id":"mensagem"'), "ui.widgets[9]"],
        ["dois message_editor", Mut(b, '{"id":"log"', '{"id":"m2","type":"message_editor","label":"M"},{"id":"log"'), "ui.widgets[8]"],
        ["widget id repetido", Mut(b, '"id":"progresso"', '"id":"estado"'), "ui.widgets[3].id"],
        ["id de set repetido", Mut(b, '"id":"progresso"', '"id":"total"'), "ui.widgets[3].id"],
        ["stats sem itens", Mut(b, '"items":[{"id":"total","label":"Total","tone":"ok","format":"number"}]', '"items":[]'), "ui.widgets[2].items"],
        ["tone invalido", Mut(b, '"tone":"ok"', '"tone":"pink"'), "ui.widgets[2].items[1].tone"],
        ["format invalido", Mut(b, '"format":"number"', '"format":"hex"'), "ui.widgets[2].items[1].format"],
        ["cor no esquema", Mut(b, '"tone":"ok","format"', '"color":"red","format"'), "ui.widgets[2].items[1]"],
        ["text tone invalido", Mut(b, '"tone":"info"', '"tone":"red"'), "ui.widgets[4].tone"],
        ["actions widget acao inexistente", Mut(b, '"actions":["pausar"]', '"actions":["nada"]'), "ui.widgets[5].actions[1]"],
        ["actions widget vazio", Mut(b, '"actions":["pausar"]', '"actions":[]'), "ui.widgets[5].actions"],
        ["tabela key fora das colunas", Mut(b, '"key":"ficha"', '"key":"nada"'), "ui.widgets[6].key"],
        ["max_rows 5001", Mut(b, '"max_rows":100', '"max_rows":5001'), "ui.widgets[6].max_rows"],
        ["max_rows 0", Mut(b, '"max_rows":100', '"max_rows":0'), "ui.widgets[6].max_rows"],
        ["width 39", Mut(b, '"width":110', '"width":39'), "ui.widgets[6].columns[2].width"],
        ["width 601", Mut(b, '"width":110', '"width":601'), "ui.widgets[6].columns[2].width"],
        ["coluna format html", Mut(b, '"format":"text"', '"format":"html"'), "ui.widgets[6].columns[2].format"],
        ["coluna id repetido", Mut(b, '"id":"status","label":"Status"', '"id":"ficha","label":"Status"'), "ui.widgets[6].columns[2].id"],
        ["tone de coluna invalido", Mut(b, '"tones":{"ok":"ok"}', '"tones":{"ok":"roxo"}'), "ui.widgets[6].columns[2].tones"],
        ["tones nao objeto", Mut(b, '"tones":{"ok":"ok"}', '"tones":["ok"]'), "ui.widgets[6].columns[2].tones"],
        ["filter texto", Mut(b, '"filter":true,"columns"', '"filter":"sim","columns"'), "ui.widgets[6].filter"],
        ["max_lines 49", Mut(b, '"max_lines":100', '"max_lines":49'), "ui.widgets[8].max_lines"],
        ["max_lines 501", Mut(b, '"max_lines":100', '"max_lines":501'), "ui.widgets[8].max_lines"],
        ["editor max_length 20001", Mut(b, '"max_length":4000', '"max_length":20001'), "ui.widgets[7].max_length"],
        ["editor sem label", Mut(b, '"label":"Mensagem",', ''), "ui.widgets[7]"],
        ["hint longo", Mut(b, '"hint":"Dica"', '"hint":"' Format("{:201}", "") 'x"'), "ui.widgets[7].hint"],
        ["results chave", Mut(b, '"copy_header_default":true', '"copy_header_default":true,"x":1'), "ui.results"],
        ["results copy texto", Mut(b, '"copy_header_default":true', '"copy_header_default":"sim"'), "ui.results.copy_header_default"],
        ["guide chave", Mut(b, '"label":"Manual",', '"label":"Manual","x":1,'), "ui.guide"],
        ["guide label longo", Mut(b, '"label":"Manual"', '"label":"' Format("{:30}", "") 'x"'), "ui.guide.label"],
        ["guide intro html", Mut(b, '"intro":"Para que serve."', '"intro":"<b>oi</b>"'), "ui.guide.intro"],
        ["guide sem secoes", Mut(b, ',"sections":[{"title":"Antes"', ',"x":[{"title":"Antes"'), "ui.guide"],
        ["guide secoes vazias", Mut(b, '"sections":[{"title":"Antes","steps":["Abra o Chrome.","Entre no site."]}]', '"sections":[]'), "ui.guide.sections"],
        ["guide secao sem titulo", Mut(b, '{"title":"Antes",', '{'), "ui.guide.sections[1]"],
        ["guide passos vazios", Mut(b, '"steps":["Abra o Chrome.","Entre no site."]', '"steps":[]'), "ui.guide.sections[1].steps"],
        ["guide passo numero", Mut(b, '"Entre no site."', '5'), "ui.guide.sections[1].steps[2]"],
        ["guide passo longo", Mut(b, '"Entre no site."', '"' Format("{:300}", "") 'x"'), "ui.guide.sections[1].steps[2]"],
        ["guide passo html", Mut(b, '"Entre no site."', '"<script>x</script>"'), "ui.guide.sections[1].steps[2]"],
        ["guide passo controle", Mut(b, '"Entre no site."', '"linha\nnova"'), "ui.guide.sections[1].steps[2]"],
    ]
    for c in ui
        ExpectUiError(c[2], c[3], c[1])
}

PanelSchemaCounts() {
    head := '{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"e","type":"status"}]'
    act := '{"id":"a#","label":"A"}'
    ExpectUiError('{"ui":{"actions":[' Rep(21, act) '],"widgets":[{"id":"e","type":"status"}]}}', "ui.actions", "21 acoes")
    ExpectUiError('{"ui":{"actions":[],"widgets":[{"id":"e","type":"status"}]}}', "ui.actions", "0 acoes")
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[' Rep(21, '{"id":"w#","type":"progress"}') ']}}', "ui.widgets", "21 widgets")
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[]}}', "ui.widgets", "0 widgets")
    tool := '"toolbar":[' Rep(9, '"a"') ']'
    ExpectUiError(head ',"guide":{"sections":[' Rep(11, '{"title":"T#","steps":["P"]}') ']}}}', "ui.guide.sections", "11 secoes no guide")
    ExpectUiError(head ',"guide":{"sections":[{"title":"T","steps":[' Rep(13, '"P#"') ']}]}}}', "ui.guide.sections[1].steps", "13 passos")
    AssertEq(Chk(head ',"guide":{"sections":[' Rep(10, '{"title":"T#","steps":[' Rep(12, '"P#"') ']}') ']}}}')["error"], "", "10 secoes x 12 passos")
    ExpectUiError(head ',' tool '}}', "ui.toolbar", "9 itens na toolbar")
    cols := Rep(21, '{"id":"c#","label":"C"}')
    ExpectUiError(head ',"x":0}}', "ui", "chave desconhecida")
    t := '{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"t","type":"table","label":"T","key":"c1","columns":[' cols ']}]}}'
    r := Chk(t)
    AssertEq(r["ui"], "")
    AssertContains(r["error"], "ui.widgets[1].columns: mais de 20 colunas")
    items := Rep(13, '{"id":"i#","label":"I"}')
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"s","type":"stats","items":[' items ']}]}}', "ui.widgets[1].items", "13 itens de stats")
    tones := Rep(21, '"v#":"ok"')
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A"}],"widgets":[{"id":"t","type":"table","label":"T","key":"c","columns":[{"id":"c","label":"C","tones":{' tones '}}]}]}}', "tones", "21 tons")
    fields := Rep(9, '{"id":"f#","type":"text","label":"F"}')
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A","fields":[' fields ']}],"widgets":[{"id":"e","type":"status"}]}}', "ui.actions[1].fields", "9 campos na acao")
    sf := Rep(41, '{"id":"f#","type":"text","label":"F"}')
    ExpectSettingsError('{"settings":{"fields":[' sf ']}}', "settings.fields", "41 campos")
    ExpectSettingsError('{"settings":{"fields":[]}}', "settings.fields", "0 campos")
    opts := Rep(51, '{"value":"v#","label":"V"}')
    ExpectSettingsError('{"settings":{"fields":[{"id":"s","type":"select","label":"S","options":[' opts ']}]}}', "options", "51 opcoes")
    ExpectSettingsError('{"settings":{"fields":[{"id":"s","type":"select","label":"S","options":[]}]}}', "options", "0 opcoes")
    ExpectSettingsError('{"settings":{"fields":[{"id":"s","type":"select","label":"S"}]}}', "options", "select sem options")
    acc := Rep(6, '".e#"')
    ExpectUiError('{"ui":{"actions":[{"id":"a","label":"A","fields":[{"id":"f","type":"file","label":"F","accept":[' acc ']}]}],"widgets":[{"id":"e","type":"status"}]}}', "accept", "6 extensoes")
}

PanelSchemaBlocks() {
    for c in [['{"ui":[]}', "ui"], ['{"ui":"x"}', "ui"], ['{"ui":null}', "ui"], ['{"ui":5}', "ui"], ['{"ui":{}}', "ui"]]
        ExpectUiError(c[1], c[2], c[1])
    for c in [['{"settings":5}', "settings"], ['{"settings":{}}', "settings"], ['{"settings":{"fields":"x"}}', "settings.fields"]]
        ExpectSettingsError(c[1], c[2], c[1])
    ; bloco invalido nao derruba o outro, mas o erro fica registrado
    r := Chk(Mut(PanelBase(), '"style":"primary"', '"style":"huge"'))
    AssertEq(r["ui"], "")
    AssertTrue(IsObject(r["settings"]), "settings valido continua")
    AssertContains(r["error"], "ui.actions[1].style")
    r := Chk(Mut(PanelBase(), '"fields":[{"id":"cc"', '"fields":[{"id":"CC"'))
    AssertTrue(IsObject(r["ui"]), "ui valida continua")
    AssertEq(r["settings"], "")
    AssertContains(r["error"], "settings")
    ; campos de configuracao
    s := '{"settings":{"fields":[{"id":"a","type":"text","label":"A"},{"id":"b","type":"checkbox","label":"B"}]}}'
    cases := [
        ["grupo campo desconhecido", Mut(s, '"fields":[{"id":"a"', '"groups":[{"label":"G","fields":["zz"]}],"fields":[{"id":"a"'), "settings.groups[1].fields[1]"],
        ["campo em dois grupos", Mut(s, '"fields":[{"id":"a"', '"groups":[{"label":"G","fields":["a"]},{"label":"H","fields":["a"]}],"fields":[{"id":"a"'), "settings.groups[2].fields[1]"],
        ["grupo sem label", Mut(s, '"fields":[{"id":"a"', '"groups":[{"fields":["a"]}],"fields":[{"id":"a"'), "settings.groups[1]"],
        ["id repetido", Mut(s, '"id":"b"', '"id":"a"'), "settings.fields[2].id"],
        ["secret com default", Mut(s, '"type":"checkbox","label":"B"', '"type":"secret","label":"B","default":"x"'), "settings.fields[2]"],
        ["file em settings", Mut(s, '"type":"checkbox","label":"B"', '"type":"file","label":"B","accept":[".csv"]'), "settings.fields[2].type"],
        ["select default fora", Mut(s, '"type":"text","label":"A"', '"type":"select","label":"A","options":[{"value":"x","label":"X"}],"default":"y"'), "settings.fields[1].default"],
        ["opcao repetida", Mut(s, '"type":"text","label":"A"', '"type":"select","label":"A","options":[{"value":"x","label":"X"},{"value":"x","label":"Y"}]'), "settings.fields[1].options[2].value"],
        ["opcao value longo", Mut(s, '"type":"text","label":"A"', '"type":"select","label":"A","options":[{"value":"' Format("{:101}", "") 'x","label":"X"}]'), "settings.fields[1].options[1].value"],
        ["min maior que max", Mut(s, '"type":"text","label":"A"', '"type":"number","label":"A","min":5,"max":1'), "settings.fields[1]"],
        ["default fora do intervalo", Mut(s, '"type":"text","label":"A"', '"type":"number","label":"A","min":1,"max":3,"default":9'), "settings.fields[1].default"],
        ["integer com decimal", Mut(s, '"type":"text","label":"A"', '"type":"number","label":"A","integer":true,"default":1.5'), "settings.fields[1].default"],
        ["number default texto", Mut(s, '"type":"text","label":"A"', '"type":"number","label":"A","default":"1"'), "settings.fields[1].default"],
        ["checkbox default texto", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","default":"sim"'), "settings.fields[2].default"],
        ["text max_length 2001", Mut(s, '"type":"text","label":"A"', '"type":"text","label":"A","max_length":2001'), "settings.fields[1].max_length"],
        ["text max_length 0", Mut(s, '"type":"text","label":"A"', '"type":"text","label":"A","max_length":0'), "settings.fields[1].max_length"],
        ["textarea max_length 20001", Mut(s, '"type":"text","label":"A"', '"type":"textarea","label":"A","max_length":20001'), "settings.fields[1].max_length"],
        ["secret max_length 501", Mut(s, '"type":"checkbox","label":"B"', '"type":"secret","label":"B","max_length":501'), "settings.fields[2].max_length"],
        ["textarea rows 1", Mut(s, '"type":"text","label":"A"', '"type":"textarea","label":"A","rows":1'), "settings.fields[1].rows"],
        ["textarea rows 21", Mut(s, '"type":"text","label":"A"', '"type":"textarea","label":"A","rows":21'), "settings.fields[1].rows"],
        ["rows em text", Mut(s, '"type":"text","label":"A"', '"type":"text","label":"A","rows":3'), "settings.fields[1]"],
        ["default maior que max_length", Mut(s, '"type":"text","label":"A"', '"type":"text","label":"A","max_length":2,"default":"abc"'), "settings.fields[1].default"],
        ["enabled_if campo inexistente", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","enabled_if":{"field":"zz","equals":true}'), "settings.fields[2].enabled_if"],
        ["enabled_if em si mesmo", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","enabled_if":{"field":"b","equals":true}'), "settings.fields[2].enabled_if"],
        ["enabled_if sem equals", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","enabled_if":{"field":"a"}'), "settings.fields[2].enabled_if"],
        ["enabled_if equals objeto", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","enabled_if":{"field":"a","equals":{}}'), "settings.fields[2].enabled_if.equals"],
        ["confirm_on sem message", Mut(s, '"type":"checkbox","label":"B"', '"type":"checkbox","label":"B","confirm_on":{"equals":true}'), "settings.fields[2].confirm_on"],
        ["accept sem ponto", Mut(s, '"type":"checkbox","label":"B"', '"type":"file","label":"B","accept":["csv"]'), "settings.fields[2]"],
        ["help longo", Mut(s, '"label":"A"', '"label":"A","help":"' Format("{:201}", "") 'x"'), "settings.fields[1].help"],
        ["chave desconhecida", Mut(s, '"label":"A"', '"label":"A","pattern":"x"'), "settings.fields[1]"],
        ["chave de settings", Mut(s, '{"settings":{', '{"settings":{"extra":1,'), "settings"],
    ]
    for c in cases
        ExpectSettingsError(c[2], c[3], c[1])
    ; datas
    d := '{"settings":{"fields":[{"id":"d","type":"date","label":"D","min_date":"2026-05-10"}]}}'
    AssertEq(Chk(d)["error"], "")
    ExpectSettingsError(Mut(d, '2026-05-10', '2026-13-01'), "settings.fields[1].min_date", "mes 13")
    ExpectSettingsError(Mut(d, '2026-05-10', '2025-02-29'), "settings.fields[1].min_date", "29 de fevereiro fora de ano bissexto")
    ExpectSettingsError(Mut(d, '2026-05-10', 'ontem'), "settings.fields[1].min_date", "texto")
    AssertEq(Chk(Mut(d, '2026-05-10', '2024-02-29'))["error"], "", "ano bissexto")
}

PanelSchemaHardening() {
    ; "$" do PCRE aceitaria "\n" no fim: ids, datas e extensoes usam \z
    ExpectUiError(Mut(PanelBase(), '"id":"pausar"', '"id":"pausar\n"'), "ui.actions[2].id", "id com \\n final")
    d := '{"settings":{"fields":[{"id":"d","type":"date","label":"D","min_date":"2026-05-10"}]}}'
    ExpectSettingsError(Mut(d, '2026-05-10', '2026-05-10\n'), "settings.fields[1].min_date", "data com \\n final")
    f := '{"ui":{"actions":[{"id":"a","label":"A","fields":[{"id":"f","type":"file","label":"F","accept":[".csv"]}]}],"widgets":[{"id":"e","type":"status"}]}}'
    ExpectUiError(Mut(f, '".csv"', '".csv\n"'), "accept[1]", "extensao com \\n final")
    ; numeros nao finitos ou enormes nao derrubam nada
    n := '{"settings":{"fields":[{"id":"n","type":"number","label":"N","integer":true,"default":1}]}}'
    ExpectSettingsError(Mut(n, '"default":1', '"default":1e+999'), "settings.fields[1].default", "1e+999")
    ExpectSettingsError(Mut(n, '"default":1', '"min":-1e+999'), "settings.fields[1].min", "-1e+999")
    ExpectSettingsError(Mut(n, '"default":1', '"max":2e+15'), "settings.fields[1].max", "acima de 1e15")
    ; default de texto sem caractere de controle (textarea aceita \n e \t)
    t := '{"settings":{"fields":[{"id":"t","type":"text","label":"T","default":"ab"}]}}'
    ExpectSettingsError(Mut(t, '"ab"', '"a\u0001b"'), "settings.fields[1].default", "controle no default")
    ExpectSettingsError(Mut(t, '"ab"', '"a\nb"'), "settings.fields[1].default", "\\n em text")
    ta := Mut(t, '"type":"text"', '"type":"textarea"')
    AssertEq(Chk(Mut(ta, '"ab"', '"a\nb\tc"'))["error"], "", "textarea aceita \\n e \\t")
    ExpectSettingsError(Mut(ta, '"ab"', '"a\u0001b"'), "default", "controle em textarea")
}

PanelSchemaNoEcho() {
    r := Chk(Mut(PanelBase(), '"label":"Pausar"', '"label":"<script>alert(1)</script>"'))
    AssertNotContains(r["error"], "script")
    AssertNotContains(r["error"], "alert")
    r := Chk(Mut(PanelBase(), '"style":"primary"', '"style":"SEGREDO-123"'))
    AssertNotContains(r["error"], "SEGREDO")
    r := Chk(Mut(PanelBase(), '"idle_timeout_minutes":60', '"idle_timeout_minutes":60,"CHAVE-HOSTIL":1'))
    AssertNotContains(r["error"], "HOSTIL")
    AssertTrue(StrLen(r["error"]) > 0 && StrLen(r["error"]) <= 200, "mensagem curta")
}

PanelDiscovery() {
    dir := TempDir("pdisc")
    good := '{"ui":{"actions":[{"id":"iniciar","label":"Iniciar"}],"widgets":[{"id":"estado","type":"status"}]}}'
    WriteText(dir "\good\bot.ahk", "x := 1")
    WriteText(dir "\good\bot.json", good)
    WriteText(dir "\cfg\bot.ahk", "x := 1")
    WriteText(dir "\cfg\bot.json", '{"settings":{"fields":[{"id":"a","type":"text","label":"A"}]}}')
    WriteText(dir "\bad\bot.ahk", "x := 1")
    WriteText(dir "\bad\bot.json", '{"name":"Ruim","ui":{"actions":[],"widgets":[]}}')
    WriteText(dir "\none\bot.ahk", "x := 1")
    WriteText(dir "\huge\bot.ahk", "x := 1")
    WriteText(dir "\huge\bot.json", '{"name":"Grande","ui":{"actions":[{"id":"a","label":"' Format("{:300000}", "") '"}]}}')
    byId := Map()
    for b in Discovery.Discover(dir, { minutesSaved: 0, timeoutSec: 0 })
        byId[b["id"]] := b
    AssertEq(byId["good"]["protocol"], 2)
    AssertTrue(IsObject(byId["good"]["ui"]))
    AssertEq(byId["good"]["ui_error"], "")
    AssertEq(byId["cfg"]["protocol"], 2)
    AssertTrue(IsObject(byId["cfg"]["settings"]))
    AssertEq(byId["cfg"]["ui"], "")
    AssertEq(byId["bad"]["protocol"], 1)
    AssertEq(byId["bad"]["ui"], "")
    AssertEq(byId["bad"]["name"], "Ruim", "bot invalido continua carregando")
    AssertContains(byId["bad"]["ui_error"], "ui.actions")
    AssertEq(byId["none"]["protocol"], 1)
    AssertEq(byId["none"]["ui_error"], "")
    AssertEq(byId["huge"]["protocol"], 1)
    AssertTrue(byId["huge"]["ui_error"] != "", "bot.json gigante e recusado")
}

PanelRouterView() {
    env := RouterEnv()
    env.AddBot("plain", "x := 1")
    env.AddBot("painel", "x := 1", '{"ui":{"actions":[{"id":"iniciar","label":"Iniciar"}],"widgets":[{"id":"e","type":"status"}]},"settings":{"fields":[{"id":"a","type":"text","label":"A"}]}}')
    env.AddBot("ruim", "x := 1", '{"ui":{"actions":[]}}')
    list := env.Call("GET", "/api/bots")["body"]
    byId := Map()
    for v in list
        byId[v["id"]] := v
    p := byId["plain"]
    AssertEq(p["protocol"], 1)
    AssertTrue(p["ui"] == JSON.null)
    AssertTrue(p["ui_error"] == JSON.null)
    AssertTrue(p["has_settings"] == JSON.false)
    AssertEq(p["config_missing"].Length, 0)
    AssertTrue(p["panel_open"] == JSON.false)
    q := byId["painel"]
    AssertEq(q["protocol"], 2)
    AssertEq(q["ui"]["actions"][1]["id"], "iniciar")
    AssertTrue(q["has_settings"] == JSON.true)
    AssertTrue(q["ui_error"] == JSON.null)
    AssertFalse(q.Has("settings"), "o esquema de settings so sai pela rota de config")
    r := byId["ruim"]
    AssertEq(r["protocol"], 1)
    AssertTrue(r["ui"] == JSON.null)
    AssertContains(r["ui_error"], "ui.actions")
    ; tudo serializa em JSON
    AssertContains(Jsn.Dump(list), '"protocol":2')
    env.Close()
}

PanelChains() {
    env := RouterEnv()
    env.AddBot("a", "x := 1")
    env.AddBot("p", "x := 1", '{"ui":{"actions":[{"id":"iniciar","label":"Iniciar"}],"widgets":[{"id":"e","type":"status"}]}}')
    env.AddBot("s", "x := 1", '{"settings":{"fields":[{"id":"a","type":"text","label":"A"}]}}')
    res := env.Call("POST", "/api/chains", "", Map("name", "Com painel", "steps", ["a", "p"]))
    AssertEq(res["status"], 422)
    AssertContains(res["body"]["error"], "painel")
    AssertEq(env.Call("GET", "/api/chains")["body"].Length, 0, "nada foi gravado")
    res := env.Call("POST", "/api/chains", "", Map("name", "So settings", "steps", ["a", "s"]))
    AssertEq(res["status"], 200, "bot so com settings pode (protocolo 2, sem ui)")
    AssertEq(env.ctx.catalog.Lookup("s")["protocol"], 2)
    id := res["body"]["id"]
    AssertEq(env.Call("PUT", "/api/chains/" id, "", Map("name", "So settings", "steps", ["s", "p"]))["status"], 422)
    AssertEq(env.Call("GET", "/api/chains")["body"][1]["steps"].Length, 2)
    AssertEq(env.Call("GET", "/api/chains")["body"][1]["steps"][2], "s", "edicao recusada nao altera")
    AssertEq(env.Call("POST", "/api/chains", "", Map("name", "Inexistente", "steps", ["zz", "p"]))["status"], 400, "bot desconhecido continua 400")
    ; o bot ganha ui depois que a cadeia foi gravada: rodar recusa
    WriteText(env.root "\bots\s\bot.json", '{"ui":{"actions":[{"id":"iniciar","label":"Iniciar"}],"widgets":[{"id":"e","type":"status"}]}}')
    env.ctx.catalog.Refresh()
    res := env.Call("POST", "/api/chains/" id "/run")
    AssertEq(res["status"], 422)
    AssertContains(res["body"]["error"], "painel")
    AssertEq(env.Call("GET", "/api/chain-runs")["body"].Length, 0, "nao iniciou nenhum passo")
    env.Close()
}
