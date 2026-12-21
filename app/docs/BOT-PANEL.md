# Painel de bot dentro do orquestrador (protocolo 2)

Contrato para rodar bots dentro do orquestrador, em abas, sem a janela própria do bot.
Decisões: [ADR 0007](adr/0007-canal-bidirecional-e-painel.md) (canal e painel) e
[ADR 0008](adr/0008-excecao-de-privacidade-do-painel.md) (exceção de privacidade).
O contrato da ponte UI ⇄ AHK continua em [BRIDGE.md](BRIDGE.md). Este documento só acrescenta coisas.

## 1. Visão geral

```
UI (aba do bot) ──req──▶ AHK (rotas) ──stdin JSON──▶ processo do bot (SDK v2)
UI ◀──event "panel"──── PanelStore (memória) ◀──stdout ORCH_UI/RESULT/PROMPT/ACK── bot
```

- **Protocolo 2**: bots cujo `bot.json` declara `ui` e/ou `settings` válidos. Só eles recebem stdin.
  Bots sem esses blocos continuam no protocolo 1, como hoje (só stdout).
- **Sessão = execução.** Iniciar o bot abre uma execução, que pode rodar vários lotes. A execução termina
  quando o operador encerra a sessão, quando o bot chama `OrchDone`, quando o processo cai ou por ociosidade
  (seção 8). A aba e os resultados ficam até o operador fechar a aba.
- **Sem JS por bot.** A UI desenha o painel a partir do esquema `ui` do `bot.json` (seção 4), sempre com `textContent`.
- **A janela do Chrome continua externa.** O painel controla o bot, não o navegador.
- Os bots passam a rodar só dentro do orquestrador. A GUI própria do bot é removida.

## 2. Orquestrador → bot (stdin)

### 2.1 Canal
- Pipe anônimo dedicado. A ponta de leitura é herdada pelo filho como `hStdInput`. A ponta de escrita fica com o
  host, **não herdável** (`SetHandleInformation(..., HANDLE_FLAG_INHERIT, 0)`) e em modo **não bloqueante**
  (`SetNamedPipeHandleState` com `PIPE_NOWAIT`). Buffer do pipe: 64 KB.
- O host roda numa thread só e **nunca bloqueia**. Escritas parciais são aceitas: o restante fica na fila e é
  reenviado no `Pump` (a cada ~100 ms).
- Fila de saída por execução: no máximo **64 comandos** ou **256 KB** pendentes. Se encher, a rota responde 503.
- Quando a execução termina, o host fecha a ponta de escrita. O bot vê o pipe quebrado e deve sair (o SDK trata isso).

### 2.2 Formato
Uma linha por comando: JSON UTF-8 sem BOM, terminado em `\n`, com no máximo **64 KB** (o host recusa com 413
qualquer comando que passe de 60 KB serializado).

```json
{"cmd":"action","id":7,"name":"iniciar","args":{"data":"2026-12-18"}}
```

| Campo | Tipo | Regra |
|-------|------|-------|
| `cmd` | texto | `action`, `config`, `prompt_reply`, `ping` ou `shutdown` |
| `id` | inteiro | começa em 1 e cresce a cada comando da execução; é o mesmo `id` do `ORCH_ACK` |
| `name` | texto | só em `action`: id da ação, já validado contra o `bot.json` |
| `args` | objeto | sempre presente (pode ser `{}`) |

| `cmd` | Quando | `args` | ACK |
|-------|--------|--------|-----|
| `config` | primeira linha logo após o spawn; e de novo a cada `PUT /config` com o bot rodando | `{"values":{...}}` com **todos** os campos, inclusive o texto dos segredos | obrigatório |
| `action` | operador clicou numa ação | campos da ação, validados pelo host | obrigatório em até 10 s |
| `prompt_reply` | operador respondeu um `ORCH_PROMPT` | `{"prompt_id":"p3","answer":true}` | opcional (ignorado) |
| `ping` | diagnóstico | `{}` | obrigatório |
| `shutdown` | encerrar a sessão (botão, parar, ociosidade, 24 h, encerramento do orquestrador) | `{"reason":"operador"\|"ocioso"\|"limite_24h"\|"encerrando"}` | opcional |

Ao receber `shutdown`, o bot tem **5 s** para chamar `OrchDone` e sair. Depois disso o host usa o caminho atual
(`WM_CLOSE` e, 3 s depois, `TerminateJobObject`).

## 3. Bot → orquestrador (stdout)

Novos tipos no mesmo parser de `protocol.ahk`, com o mesmo limite de **64 KB por linha** (é o limite efetivo, `Runner.MaxLineBytes`; o 1 MB de 7.1 é só do evento). Aninhamento de JSON acima de 64 níveis é recusado. Acima de 3000 linhas de painel por segundo, o excedente é descartado com aviso único. O resto do protocolo
1 (`ORCH_LOG`, `ORCH_ITEMS`, `ORCH_DONE`...) continua igual e continua **mascarado e gravado**.

Regra de privacidade do parser (obrigatória): conteúdo de `ORCH_UI`, `ORCH_RESULT`, `ORCH_PROMPT` e `ORCH_ACK`
**nunca** vira log de texto. Linha inválida, truncada (> 64 KB) ou acima de limite é descartada e gera só um
aviso fixo, sem o conteúdo, no máximo uma vez por tipo e execução. Exemplo: `ORCH_UI inválido: operação desconhecida`.
O fallback atual ("linha desconhecida vira log") **não** vale para esses prefixos.

### 3.1 `ORCH_UI` (estado do painel)
`ORCH_UI <json>` com um campo `op`.

| `op` | Exemplo | Efeito |
|------|---------|--------|
| `status` | `{"op":"status","state":"running","message":"Pesquisando","current":"Contrato 4410"}` | estado da sessão; libera ou bloqueia ações (`when`) |
| `set` | `{"op":"set","values":{"total":120,"enviados":30,"dica":"Abra o Chrome","progresso":{"current":30,"total":120}}}` | valores de itens de `stats`, de widgets `text`, `progress` e `message_editor` |
| `rows` | `{"op":"rows","table":"fila","rows":[{"ficha":"2026001","status":"enviado"}],"remove":["2026000"]}` | upsert por `key` da tabela (mescla colunas) e remoção por chave |
| `log` | `{"op":"log","level":"warn","message":"Ficha 2026001 sem e-mail"}` | linha no widget `log` (anel em memória) |
| `clear` | `{"op":"clear","target":"fila"}` | limpa uma tabela, o `log` (`"log"`) ou tudo (`"*"`) |

- `state`: `idle`, `running`, `paused`, `stopping`, `done` ou `error`. O host usa `starting` até o primeiro
  `status` chegar: esse primeiro `status` é o sinal de que o bot está pronto. O SDK v2 manda `idle` ao iniciar.
- `message` ≤ 200 caracteres, `current` ≤ 200.
- `level` do log: `info`, `success`, `warn`, `error`. `message` ≤ 2000 caracteres.
- `set`: cada chave precisa ser um id declarado (item de `stats`, widget `text`, `progress` ou `message_editor`).
  Chave desconhecida é ignorada (aviso único). Valor de `text`/item: texto ≤ 500 ou número. Valor de `progress`:
  `{"current":n,"total":n,"label":"..."}`. Valor de `message_editor`: seção 6.
- `rows`: cada linha é um objeto `{coluna: valor}` e precisa da coluna `key` da tabela. Valores: texto ≤ 2000 ou número.
  No máximo 500 linhas por linha de stdout.

### 3.2 `ORCH_ACK` (resposta a comando)
```json
{"id":7,"ok":true}
{"id":7,"ok":true,"data":{"text":"Olá Maria, segue o boleto..."}}
{"id":7,"ok":false,"error":"O lote já está rodando."}
```
- `ok: true` quer dizer **aceito**, não "terminado". Trabalho longo segue por `ORCH_UI`.
- `data` ≤ 32 KB, devolvido como corpo da rota (ex.: prévia de mensagem). `error` ≤ 500 caracteres, mostrado ao operador.
- ACK para `id` desconhecido ou já respondido é ignorado.

### 3.3 `ORCH_PROMPT` (confirmação pedida pelo bot)
```json
{"id":"p3","kind":"confirm","title":"Confirmar execução","message":"Detectados 42 contratos. Tempo estimado: 1 min 24 s. Iniciar?","ok_label":"Iniciar","cancel_label":"Cancelar"}
```
- `id`: texto `^[A-Za-z0-9_-]{1,32}$`, único na execução. `kind`: só `confirm` por enquanto.
- `title` ≤ 80, `message` ≤ 1000, rótulos ≤ 30 (opcionais).
- No máximo 4 perguntas pendentes; a quinta é descartada (aviso único) e o SDK recebe `answer:false`.
- A resposta volta como `prompt_reply`. Se a sessão terminar antes, a pergunta some e o bot não recebe nada
  (o SDK devolve `false` por tempo esgotado ou pipe fechado).

### 3.4 `ORCH_RESULT` (resultado para copiar)
Resultado = tabela com título, enviada em partes.

```json
{"op":"begin","id":"lote-1432-achados","title":"Lote 14:32 · Achados","columns":[{"id":"contrato","label":"Contrato"},{"id":"telefone","label":"Telefone"},{"id":"status","label":"Status"}],"status_column":"status"}
{"op":"rows","id":"lote-1432-achados","rows":[["4410","11999990000","Aberto"],["4411","11988880000","Encerrado"]]}
{"op":"end","id":"lote-1432-achados","summary":"12 achados, 3 sem resultado, 1 tempo esgotado"}
```
- `id`: `^[A-Za-z0-9_.-]{1,64}$`. Repetir um `id` já encerrado é erro (descartado).
- `columns`: 1 a 20, `id` `^[a-z][a-z0-9_]{0,39}$`, `label` ≤ 60. `status_column` (opcional) aponta para uma coluna:
  ela habilita "Copiar por status".
- `rows`: listas na ordem das colunas (formato compacto). Célula: texto ≤ 2000 ou número.
- Atalho: `begin` pode trazer `rows` e `"end":true`.
- Resultado sem `end` quando o processo termina fica marcado `incompleto: true`.

## 4. `bot.json`: blocos `ui` e `settings`

O esquema vem de arquivo do bot e é tratado como **entrada não confiável**: `discovery.ahk` valida tudo.
Bloco inválido → o bot é carregado **sem** `ui`/`settings` e a lista de bots traz `ui_error` com o motivo
(ex.: `ui.widgets[2].columns: mais de 20 colunas`). O bot continua podendo rodar no protocolo 1.

Regras gerais:
- Ids: `^[a-z][a-z0-9_]{0,39}$`, únicos dentro do bot (ações, widgets, itens de `stats`, campos e colunas
  ficam em espaços separados, menos os ids usados em `set`, que precisam ser únicos entre si).
- Textos de rótulo: 1 a 60 caracteres; `help`/`hint` ≤ 200; mensagens de confirmação ≤ 300.
- Chave desconhecida em qualquer nível é erro (pega erro de digitação cedo).
- Nada de HTML, cor ou CSS no esquema. Só os `style`/`tone` enumerados abaixo.

### 4.1 `ui`
```json
"ui": {
  "idle_timeout_minutes": 120,
  "actions":  [ ...Ação ],
  "toolbar":  ["abrir_chrome", "iniciar", "pausar", "continuar", "cancelar"],
  "widgets":  [ ...Widget ],
  "sections": [ {"id":"painel","label":"Dashboard","widgets":["resumo","fila","log"]} ],
  "results":  {"label":"Ver resultados","copy_header_default":false},
  "guide":    {"label":"Como usar","intro":"...","sections":[{"title":"Antes de começar","steps":["...","..."]}]}
}
```

| Campo | Regra |
|-------|-------|
| `idle_timeout_minutes` | inteiro 5 a 1440; padrão 120 (seção 8) |
| `actions` | 1 a 20 ações; é a **lista branca** de comandos aceitos pelo host |
| `toolbar` | ids de ações (0 a 8), sempre visíveis no topo da aba |
| `widgets` | 1 a 20 |
| `sections` | opcional, 2 a 8. Sem `sections`: página única com os widgets na ordem. Com `sections`: menu lateral (como o WhatsApp); cada widget aparece em exatamente uma seção |
| `results` | opcional. Mostra o botão "Ver resultados" (aparece quando existe ao menos um `ORCH_RESULT`) |
| `guide` | opcional. Manual do bot: botão "Como usar" no topo da aba (sempre visível, mesmo sem sessão) que abre um modal. `label?` ≤ 30 (padrão "Como usar"), `intro?` ≤ 300, `sections` 1 a 10 de `{title ≤ 60, steps: 1 a 12 textos ≤ 300}`. Só texto, sem HTML; os passos aparecem numerados |

**Ação**
```json
{"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"],"confirm":"Iniciar o envio?","inline":false,
 "fields":[{"id":"data","type":"date","label":"Data dos pagamentos","default":"today","required":true}]}
```
| Campo | Regra |
|-------|-------|
| `id` | regra de id; sem ponto (ids com ponto são reservados para ações geradas por widgets, seção 6) |
| `label` | ≤ 30 |
| `style` | `primary`, `default` (padrão) ou `danger` |
| `when` | estados em que a ação vale; padrão: todos menos `starting` e `stopping`. O host recusa com 409 fora deles |
| `confirm` | opcional: a UI pede confirmação antes de enviar |
| `fields` | 0 a 8 campos (4.3). Sem `inline`, a UI abre um modal pedindo os campos |
| `inline` | `true`: os campos aparecem dentro do widget `actions` (ex.: área para colar contatos) |

**Widgets**

| `type` | Campos | Uso |
|--------|--------|-----|
| `status` | `id` | selo do estado + `message` + `current`. No máximo 1 |
| `stats` | `id`, `items: [{id,label,tone?,format?}]` (1 a 12) | cartões de contagem. `tone`: `neutral`, `info`, `ok`, `warn`, `error`. `format`: `number`, `text`, `duration` (segundos → mm:ss) |
| `progress` | `id`, `label?` | barra; valor por `set` |
| `text` | `id`, `label?`, `tone?` | texto curto mudado pelo bot (dica, risco, rodapé) |
| `table` | `id`, `label`, `key`, `columns` (1 a 20), `max_rows` (1 a 5000, padrão 1000), `filter?` | planilha ao vivo. Coluna: `{id,label,width?(40–600),format?(text\|number\|money\|date\|datetime),tones?{valor:tone}}` (≤ 20 tons) |
| `log` | `id`, `max_lines` (50 a 500, padrão 300), `filter?` | registro ao vivo com busca e filtro de nível. No máximo 1 |
| `actions` | `id`, `label?`, `actions` (ids, 1 a 8) | grupo de botões dentro de uma seção; campos `inline` aparecem aqui |
| `message_editor` | `id`, `label`, `button_label?` (padrão "Editar mensagem"), `max_length` (1 a 20000, padrão 5000), `hint?` | resumo da mensagem escolhida + botão que abre o editor (seção 6). No máximo 1 |

Limites de memória por painel (seção 7) valem por cima de `max_rows`/`max_lines`.

### 4.2 `settings`
```json
"settings": {
  "groups": [{"label":"Outlook","fields":["cc","modo_envio"]}],
  "fields": [ ...Campo ]
}
```
- `fields`: 1 a 40. `groups` opcional (cada campo em no máximo um grupo; os soltos vão para "Geral").
- Valores salvos em `data\bot_config\<id>.json` (pasta `data\` já fica fora do Git). Segredos à parte (seção 5.4).
- O bot recebe os valores por `cmd:"config"`. Regras entre campos (ex.: "mínimo ≤ máximo") ficam no bot:
  ele responde `ok:false` no ACK e a rota devolve 422 (seção 5.4).

### 4.3 Campos (ações e configurações)
| Campo | Regra |
|-------|-------|
| `id`, `label`, `help?` | regras gerais |
| `type` | `text`, `textarea`, `number`, `select`, `checkbox`, `date`, `secret` (só em `settings`), `file` (só em ações, no máximo 1 por ação) |
| `required` | booleano, padrão `false`. Em `settings` significa **obrigatório para iniciar o bot**, não para salvar: salvar com o campo vazio (ou apagar um `secret`) é aceito e o campo passa a constar em `missing`/`config_missing`, o que bloqueia o início (422) e reabre as configurações destacando o pendente. Em ações (`commands`) continua obrigatório para enviar |
| `default` | do tipo do campo. `date` aceita `"today"`. `secret` não tem `default` |
| `max_length` | `text` 1–2000 (padrão 200); `textarea` 1–20000 (padrão 5000); `secret` 1–500 (padrão 200) |
| `rows` | só `textarea`, 2–20 |
| `min`, `max`, `integer` | só `number` |
| `options` | só `select`: 1 a 50 de `{value, label}`, `value` texto ≤ 100 |
| `min_date`, `max_date` | só `date`, `AAAA-MM-DD` ou `"today"` |
| `accept` | só `file`: 1 a 5 extensões `^\.[a-z0-9]{1,8}$` |
| `confirm_on` | só `settings`: `{"equals": valor, "message": "..."}`. A UI pede confirmação ao salvar com esse valor (ex.: ligar envio automático) |
| `enabled_if` | `{"field": id, "equals": valor}`: o campo fica desabilitado (e é enviado com o `default`) quando a condição não vale |

Validação no host (rotas `commands` e `config`): tipo, limites, `options`, datas `AAAA-MM-DD`.
Não existe `pattern` de regex no esquema (regex vinda de arquivo de terceiro é risco de travamento).

Campo `file`: a UI envia o arquivo pela rota existente `POST /api/handoff/{bot}/upload` (limite de 10 MB,
nome prefixado com data e hora para não dar 409) e manda na ação só o **nome** devolvido. O host confere que
o arquivo existe na `inbox` do bot (`SafeName`) antes de repassar; senão 422. O bot abre com `OrchInputDir()`.

## 5. Rotas novas

Corpo de erro como no resto da ponte: `{"error":"mensagem em português"}`. Nas validações de campo (422) vem
também `details: [{"field":"delay_max","message":"Precisa ser maior ou igual ao mínimo."}]`.

### 5.1 `POST /api/bots/{id}/commands`
Corpo `{"name":"iniciar","args":{"data":"2026-12-18"}}`. Assíncrona: responde quando chega o `ORCH_ACK`.

| Status | Quando |
|--------|--------|
| 200 | `{"ok":true,"data":{...}?}` |
| 400 | corpo inválido ou com campo desconhecido |
| 404 | bot não existe ou não tem `ui`; ação fora da lista branca |
| 409 | bot não está rodando; painel ainda em `starting`; ação fora de `when` |
| 413 | comando serializado > 60 KB |
| 422 | `args` inválidos (`details`) ou o bot recusou (`error` = texto do ACK) |
| 503 | fila de saída cheia ou orquestrador encerrando |
| 504 | sem ACK em 10 s (o comando pode ter sido entregue) |

Regras da rota:
- **Uma ação do operador por vez por bot**: enquanto a anterior espera o ACK, a seguinte recebe 409 "Comando
  anterior ainda pendente." (`<w>.preview` não tem efeito colateral e fica de fora).
- **504 = resultado desconhecido**: se nenhum byte do comando saiu pelo pipe, o host o tira da fila (não roda depois);
  se já saiu (ao menos em parte), o bot pode tê-lo executado. A UI não deve repetir sem olhar o painel.
- **Dois limites de tamanho**: o corpo da requisição é limitado em *caracteres* (61 440) e a linha do stdin em *bytes*
  (60 KB depois de serializada em UTF-8); a ponte recusa com 413 mensagens de `/commands` acima de 256 KB sem analisar o JSON.
- **`when` é conferido contra o último status conhecido** e é best-effort: o ACK do bot é a palavra final.

### 5.2 `GET /api/bots/{id}/panel` e `DELETE /api/bots/{id}/panel`
`GET` → 200 com a foto completa (404 se não há painel):
```json
{"bot_id":"bot_email","execution_id":812,"seq":1534,"session":"running","state":"running",
 "status":{"message":"Enviando","current":"Ficha 2026001"},
 "values":{"total":40,"enviados":12,"progresso":{"current":12,"total":40}},
 "tables":{"fila":{"rows":[{"ficha":"2026001","nome":"...","status":"enviado"}],"truncated":false}},
 "log":[{"ts":"2026-12-18T14:32:05Z","level":"info","message":"..."}],
 "results":[{"id":"lote-1","title":"Lote 14:32","columns":[...],"status_column":"status","rows":[[...]],"summary":"...","incompleto":false}],
 "prompts":[{"id":"p3","title":"...","message":"..."}],
 "limits":[{"target":"fila","message":"Limite de 1000 linhas atingido; linhas novas descartadas."}]}
```
`session`: `starting`, `running` (processo vivo) ou `ended` (processo terminou; a foto continua até fechar a aba).

`DELETE` → 200 `{"ok":true}` e descarta o painel. 409 se a execução ainda está rodando (a UI encerra a sessão
antes: `POST /stop`, espera o evento `execution` final e então `DELETE`). 404 se não existe.

### 5.3 `POST /api/bots/{id}/prompts/{prompt_id}`
Corpo `{"answer":true|false}` → 200 `{"ok":true}`. 400 corpo inválido; 404 pergunta inexistente ou já
respondida; 409 bot não está rodando; 503 fila cheia.

### 5.4 `GET` e `PUT /api/bots/{id}/config`
(`/settings` continua sendo ganho e tempo limite.)

`GET` → 200:
```json
{"schema":{"groups":[...],"fields":[...]},"values":{"cc":"cobranca@empresa.com","modo_envio":"rascunho","cob_senha":{"has_value":true}},"updated_at":"2026-12-18T14:00:00Z","missing":[]}
```
`schema`: o bloco `settings` normalizado pela validação (seção 4.2), o mesmo formato do `bot.json`; é
de onde a UI monta o formulário (`GET /api/bots` não traz o esquema de settings). `values` traz o valor efetivo
(padrão quando nada foi salvo). `missing`: ids `required` sem valor. 404 se o bot não existe ou não tem `settings`.

`PUT` corpo `{"values":{...}}`:
- O PUT **substitui tudo**: campo comum ausente → volta ao `default`. Texto vazio explícito (`""`) em `text`/`textarea`
  vale como vazio, inclusive em campo `required`.
- `secret`: texto não vazio = novo valor; ausente ou `""` = mantém; `{"clear":true}` = apaga (aceito também em `required`).
- Campo desabilitado por `enabled_if`: não é validado, volta ao `default` e é enviado ao bot com o `default`. Segredo
  desabilitado continua guardado, mas o bot recebe `""` enquanto estiver desabilitado.
- Fluxo: valida pelo esquema → se o bot está rodando, envia `cmd:"config"` e espera o ACK (10 s) → só então grava.
  Bot rodando só com `settings` (sem `ui`, sem painel) não tem como confirmar: o comando é enviado e a gravação segue.
- Só um PUT por bot por vez: outro enquanto o ACK não chegou responde 409.
- Recusa do bot (`ok:false`): sempre 422 com a mensagem fixa `O bot recusou a configuração.`; o texto livre do bot
  não é repassado. Se o bot aceitar mas a gravação falhar, a config anterior é reenviada ao bot (500 informa o resultado).

| Status | Quando |
|--------|--------|
| 200 | mesma forma do `GET` |
| 400 | corpo inválido ou campo desconhecido |
| 404 | bot sem `settings` |
| 409 | já existe um PUT desse bot esperando o ACK |
| 422 | validação do esquema (`details`) ou recusa do bot (mensagem fixa); nada é gravado |
| 500 | falha ao gravar arquivo ou Credential Manager; nada parcial fica valendo |
| 504 | bot rodando não respondeu em 10 s; nada é gravado |

`POST /api/bots/{id}/start` passa a responder **422** `Preencha as configurações obrigatórias.` com
`details` (`field`, `label`, `message`) quando `missing` não está vazio. A regra vale para qualquer início de bot
(rota, reinício, cadeia, agendamento): o `Runner` recusa com `config_missing` (cadeia: passo `infra_error`).
Segredo com `has_value` que não pode ser lido do cofre conta como faltando. Se a primeira linha `config` não puder ser
montada ou enviada, o bot é encerrado e o início falha.

**Segredos**: Windows Credential Manager (`advapi32\CredWriteW`/`CredReadW`/`CredDeleteW`, credencial
genérica, `TargetName = "OrchestratorV2/<bot_id>/<campo>"`, `CRED_PERSIST_LOCAL_MACHINE`). Se a API falhar
(política da máquina), usa DPAPI (`crypt32\CryptProtectData`, escopo do usuário) em
`data\bot_config\<id>.secrets`. O JSON de configuração guarda só `{"has_value":true,"store":"credman"|"dpapi"}`.
O texto do segredo só sai do cofre para o stdin do bot. Nunca vai para a UI, log, evento ou arquivo em claro.
Ids usados no nome da credencial e do arquivo: bot `^[A-Za-z0-9_-]{1,64}\z`, campo `^[a-z][a-z0-9_]{0,39}\z`.
Os buffers dos comandos são zerados depois de escritos no pipe.

### 5.5 `POST /api/clipboard`
Corpo `{"text":"..."}` → 200 `{"ok":true}`. O host grava em `A_Clipboard` e confere com `ClipWait(1)`.
400 corpo inválido; 413 texto > 1 MB; 500 a área de transferência não aceitou. O texto nunca é registrado.

### 5.6 Mudanças em rotas existentes
- `GET /api/bots` (e `View`): novos campos `protocol` (1 ou 2), `ui` (esquema normalizado ou `null`),
  `ui_error` (texto ou `null`), `has_settings`, `config_missing` (lista de ids) e `panel_open`.
- `POST /api/bots/{id}/start`: em bot com `ui`, cria o painel (substitui um painel antigo já `ended`).
  `close_on_done` é forçado para `false`.
- `POST /api/bots/{id}/stop`: em bot de protocolo 2, manda `shutdown` antes do caminho atual (seção 2.2).
- Cadeias: bot com `ui` não pode entrar em cadeia (criar/editar → 422; rodar → 422). Bot só com `settings` pode.

## 6. Editor de mensagens (`message_editor`)

Os modelos pertencem ao bot (ele já guarda e valida). O orquestrador só mostra e repassa.

Valor enviado pelo bot em `set` (chave = id do widget):
```json
{"presets":[{"id":"padrao","name":"Cobrança padrão","text":"Olá {{nome}}, segue o boleto da ficha {{ficha}}.","selected":true}],
 "variables":[{"placeholder":"{{nome}}","description":"Nome do cliente"},{"placeholder":"{{ficha}}","description":"Número da ficha"}],
 "syntax_hint":"Use {Olá|Oi} para variar o texto."}
```
Limites: até 50 modelos; `name` ≤ 60; `text` ≤ `max_length` do widget; até 30 variáveis.

O modal "Editar mensagem" tem: lista de modelos (novo, duplicar, renomear, excluir, usar), editor de texto,
variáveis como botões que **inserem o `placeholder` na posição do cursor**, e a prévia.

Ações geradas pelo widget (entram sozinhas na lista branca; `<w>` = id do widget):

| Ação | `args` | ACK `data` |
|------|--------|-----------|
| `<w>.save` | `{"preset_id": "padrao"\|null, "name": "...", "text": "..."}` (`null` = novo; duplicar = novo com nome "Cópia de ...") | `{"preset_id":"..."}` |
| `<w>.delete` | `{"preset_id":"..."}` | — |
| `<w>.select` | `{"preset_id":"..."}` (o modelo que o bot vai usar: "Definir como padrão" no e-mail, "Usar" no WhatsApp) | — |
| `<w>.preview` | `{"text":"..."}` | `{"text":"mensagem pronta", "error": "..."?}` |

- Depois de `save`/`delete`/`select`, o bot manda o valor atualizado por `set`.
- **A prévia é calculada pelo bot** (ADR 0007): ele aplica a sua própria sintaxe (`{{var}}` no e-mail,
  spintax no WhatsApp), as regras de validação que já tem e preenche com a primeira linha de dados real
  (ou um exemplo fixo se não houver dados). A UI chama `preview` com debounce de 500 ms e mostra `error` em vez do texto.
- Exclusão pede confirmação na UI. Sobrescrever modelo existente também (a UI sabe pelo `preset_id`).

## 7. Evento `panel` e `PanelStore`

### 7.1 Evento
`{kind:"event", type:"panel", data:{bot_id, execution_id, seq_from, seq_to, resync?, ops:[...]}}`

- Lote a cada ~300 ms por painel. Ordem: o lote pendente só é enviado antes de eventos `execution`/`chain` (o fim da
  execução nunca passa na frente das últimas operações); outros eventos (`progress`, `alert`...) não forçam o envio. Dentro do lote: `set` mesclado (o último vence), `rows` mesclado por chave,
  `status` só o último, `log` acumulado (até 200).
- Mais de 500 linhas alteradas no lote, ou mensagem acima de 1 MB → manda `{"resync":true,"ops":[]}` e a UI busca o `GET /panel`.
- `seq` cresce a cada operação aplicada. Se `seq_from` não for o último `seq` visto + 1, a UI busca a foto.
- Formato no evento: `rows` traz também `"key"` (coluna-chave da tabela) e sempre `remove` (lista, pode ser vazia);
  `log` vem como `{"op":"log","entries":[{ts,level,message}]}` (sempre lista); `resync` é booleano JSON. A ordem de
  aplicação numa mesma `rows` é: `remove`, depois `rows`. `clear` separa o que veio antes do que veio depois.
  `clear` com `"*"` limpa tabelas, log e valores (resultados ficam).
- Operações do evento: as cinco de `ORCH_UI`, mais
  `{"op":"result","result":{"id","title","row_count","summary","incompleto"}}` (sem as linhas; o modal busca a foto),
  `{"op":"prompt","prompt":{...}}`, `{"op":"prompt_closed","id":"p3"}`,
  `{"op":"session","session":"starting"|"running"|"ended","status":"success"|...?}` e
  `{"op":"limit","target":"fila","message":"..."}` e
  `{"op":"result_removed","id":"lote-1"}` (resultado antigo saiu pelo limite de 20; a UI o remove).
  O `result` (evento e foto) traz também `truncated` (linhas descartadas por limite de linhas ou de memória).

### 7.2 Memória e limites
| Limite | Valor |
|--------|-------|
| Linhas por tabela | `max_rows` (≤ 5000) |
| Linhas de log | `max_lines` (≤ 500), anel |
| Resultados por painel | 20 (o mais antigo sai, com `limit`) |
| Linhas somadas dos resultados | 10000 |
| Tamanho estimado por painel | 8 MB de memória estimada (2 B por caractere, ~64 B por Map/Array, ~48 B por entrada, 16 B por elemento, +120 B por linha de tabela) |
| Tamanho somado de todos os painéis | 32 MB |
| Idade máxima | 24 h desde a criação |

Textos de exibição acima do limite são truncados (`status.message`/`current`, `log.message`, resumo do resultado);
valores de `set`, células, ids e campos de pergunta acima do limite são descartados com um aviso fixo por tipo.
O relógio de ociosidade começa no último comando do operador **ou** na entrada em estado ocioso (o que for mais recente).

Passou do limite: a escrita nova é descartada e sai um `limit` (uma vez por alvo). Nada é gravado em disco.
O painel some ao fechar a aba (`DELETE`), ao reiniciar o orquestrador e com 24 h (manutenção periódica).

## 8. Ciclo de vida, ociosidade e heartbeat

1. Card do bot → "Abrir painel" abre a aba. Bot parado: a aba mostra "Iniciar sessão" (`POST /start`).
   Bot rodando: a aba carrega a foto (`GET /panel`).
2. Spawn → o host enfileira `cmd:"config"` (se houver `settings`) como primeira linha → o SDK responde o ACK e
   manda `ORCH_UI status idle` → painel sai de `starting`.
3. O operador roda quantos lotes quiser. Cada lote: `running` → (`paused`) → `done`/`error` + `ORCH_RESULT`.
4. Fim da sessão: botão "Encerrar sessão" (= `POST /stop` → `shutdown`), `OrchDone` do bot, processo caiu,
   ociosidade ou 24 h. A execução é gravada como hoje (itens somados de todos os lotes, ganho medido).
   O painel fica `ended` até o operador fechar a aba.

- **Ociosidade**: estado em `idle`, `paused`, `done` ou `error` e nenhum comando do operador por
  `idle_timeout_minutes` → `shutdown` com `reason:"ocioso"` e aviso no log (sem conteúdo).
- **Limite de 24 h** por sessão: `shutdown` com `reason:"limite_24h"`. É o mesmo prazo da retenção.
- **`timeout_seconds`**: em bot com `ui`, só vale se estiver escrito no `bot.json` (o padrão global não se aplica);
  conta o tempo total da sessão.
- **Heartbeat**: o SDK v2 manda `ORCH_HEARTBEAT` a cada 30 s pelo mesmo timer do stdin (timers rodam durante
  `Sleep`). A tolerância atual (180 s) continua gerando alerta: com o SDK v2 a falta de sinal quer dizer bot travado.
- `ORCH_DONE` de bot com `ui` encerra a sessão (o processo sai sozinho); não existe `close_on_done`.
- **Ao fechar o orquestrador** o host manda `shutdown` (`reason:"encerrando"`) a todos os bots de protocolo 2 e espera
  até 5 s + 3 s (caminho de força) + 2 s de folga; depois fecha os dados e sai (o Job Object mata o que sobrar).
- Vários bots podem ter abas abertas ao mesmo tempo; continua valendo uma execução por bot.
- As abas ficam **dentro da página Bots**, como guias de navegador: a primeira guia é fixa ("Bots",
  a lista de cards, não fecha); cada sessão aberta vira uma guia com nome do bot, ponto de estado e
  "x" para fechar. Abrir um bot que já tem guia apenas a seleciona. Trocar de página do orquestrador
  e voltar mantém as guias e o estado (store `panels.js`, só em memória).

## 9. Classes de dados (privacidade)

| Classe | O que é | Destino |
|--------|---------|---------|
| **A. Registro** | `ORCH_LOG`, texto solto, `ORCH_STATE_SET`, nota do `ORCH_DONE`, contagens, execuções, alertas, log técnico | mascarado (`redact`) e gravado, como hoje |
| **B. Painel ao vivo** | `ORCH_UI`, `ORCH_RESULT`, `ORCH_PROMPT`, `data`/`error` do `ORCH_ACK`, `args` de comandos, prévia de mensagem, texto copiado, respostas de `GET /panel` | **dado real, sem máscara**, só em memória (`PanelStore`, fila do stdin) e na UI. Nunca vai para Store, `applog`, nota de execução, alerta, evento `logs` ou `Debug` |
| **C. Segredo** | campos `secret` | Credential Manager (ou DPAPI). Só sai para o stdin do bot. A UI recebe `{"has_value":bool}`. O DPAPI usa o escopo do usuário e **sem entropia extra**: qualquer processo do mesmo usuário Windows consegue decifrar o `.secrets` (e ler a credencial do Credential Manager); o cofre protege contra arquivo copiado/backup, não contra código rodando como o próprio usuário |
| Configuração | campos não secretos | `data\bot_config\<id>.json`, sem máscara (é a configuração do próprio operador). Nunca registrada em log |

Regras para quem implementa:
- Mensagens de erro e `Debug` do código do painel citam só tipo, tamanho e id. Nunca conteúdo.
- A UI guarda dado de painel só em memória da página: nada de `localStorage`/`sessionStorage`.
- Bot continua sem imprimir dado pessoal em `ORCH_LOG` ou texto solto: o lugar do dado real é o painel.
- Fixtures do `mock-bridge.js` e do bot de exemplo só com dados inventados.

## 10. SDK v2 (AutoHotkey) — superfície esperada

Detalhada no passo 5 do plano. Funções mínimas:
`OrchPanelStart()` (liga o timer de ~100 ms do stdin e o heartbeat, manda `status idle`),
`OrchOnAction(nome, fn)`, `OrchOnConfig(fn)`, `OrchOnShutdown(fn)`, `OrchDefer(fn)` (agenda trabalho longo para
depois do ACK), `OrchUiStatus(estado, msg := "", atual := "")`, `OrchUiSet(valores)`, `OrchUiRows(tabela, linhas, remover := "")`,
`OrchUiLog(nivel, msg)`, `OrchUiClear(alvo)`, `OrchConfirm(titulo, msg, timeoutMs := 0)` (espera a resposta com `Sleep`;
devolve `false` em tempo esgotado ou pipe fechado), `OrchResult(id, titulo, colunas, linhas, resumo := "", statusCol := "")`
(divide em partes de ≤ 48 KB).

O handler de ação devolve `""` ou um `Map` (vira `data`) ou lança `Error` (vira `ok:false`). O SDK manda o ACK
quando o handler retorna, por isso handler de "Iniciar" valida, chama `OrchDefer` e retorna logo. O leitor do
stdin roda com `Critical` (não reentra). O SDK Python (`orchestrator_sdk.py`) fica no protocolo 1.

## 11. Esboços de `bot.json` por bot

Esboços para guiar os passos 9 a 12; os nomes finais saem da migração de cada bot.

### 11.1 bot_planetun (só dados + resultado)
```json
{
  "id": "bot_planetun", "name": "Robô Planetun", "entry": "buscarPlanetun.ahk", "type": "ahk",
  "minutes_per_item": 2,
  "ui": {
    "actions": [
      {"id":"abrir_chrome","label":"Abrir Chrome","when":["idle","done","error"]},
      {"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"],
       "fields":[{"id":"arquivo","type":"file","label":"Planilha de contratos","accept":[".csv"],"required":true}]},
      {"id":"pausar","label":"Pausar","when":["running"]},
      {"id":"continuar","label":"Continuar","when":["paused"]},
      {"id":"parar","label":"Parar","style":"danger","when":["running","paused"],"confirm":"Parar o lote atual?"}
    ],
    "toolbar": ["abrir_chrome","iniciar","pausar","continuar","parar"],
    "widgets": [
      {"id":"estado","type":"status"},
      {"id":"resumo","type":"stats","items":[
        {"id":"achados","label":"Achados","tone":"ok"},{"id":"sem_resultado","label":"Sem resultado","tone":"warn"},
        {"id":"timeouts","label":"Tempo esgotado","tone":"error"},{"id":"chrome","label":"Chrome","format":"text"}]},
      {"id":"progresso","type":"progress"},
      {"id":"instrucoes","type":"text","label":"Antes de iniciar"},
      {"id":"log","type":"log","max_lines":200}
    ],
    "results": {"label":"Ver resultados","copy_header_default":true}
  },
  "settings": {"fields":[
    {"id":"usuario","type":"text","label":"Usuário","required":true},
    {"id":"senha","type":"secret","label":"Senha","required":true},
    {"id":"empresa","type":"text","label":"Empresa"},
    {"id":"porta_cdp","type":"number","label":"Porta do Chrome (CDP)","min":1024,"max":65535,"integer":true,"default":9090}
  ]}
}
```
Resultados: `Achados` (contrato, número, status, data, sinistro, telefone; `status_column:"status"`),
`Sem resultado` e `Tempo esgotado` (só contrato). A confirmação "Detectados N contratos... Iniciar?" vira `OrchConfirm`.
Saem as hotkeys F1/F2/F3/F10/F11, os `MsgBox` e o arquivo de status em `Documentos\orchestrator\status`.

### 11.2 bot_pix-V2 (só dados + resultado)
```json
{
  "id": "Bot_PIX", "name": "Bot PIX", "entry": "bot_pix.ahk", "type": "ahk", "estimated_minutes_saved": 25.0,
  "ui": {
    "guide": {"label": "Como usar", "intro": "...", "sections": [{"title": "Passo a passo", "steps": ["..."]}]},
    "actions": [
      {"id":"abrir_chrome","label":"Abrir Chrome","when":["idle","done","error"]},
      {"id":"iniciar","label":"Iniciar","style":"primary","inline":true,"when":["idle","done","error"],
       "fields":[
         {"id":"data","type":"date","label":"Data dos pagamentos","default":"today","max_date":"today","required":true},
         {"id":"arquivo","type":"file","label":"Planilha (CSV)","accept":[".csv"],"required":false},
         {"id":"contratos","type":"textarea","label":"Ou cole ficha, valor e contrato","rows":6,"max_length":20000,"required":false}]},
      {"id":"pausar","label":"Pausar","when":["running"]},
      {"id":"continuar","label":"Continuar","when":["paused"]},
      {"id":"parar","label":"Parar","style":"danger","when":["running","paused"],"confirm":"Parar depois do contrato atual?"}
    ],
    "toolbar": ["abrir_chrome","pausar","continuar","parar"],
    "widgets": [
      {"id":"execucao","type":"actions","label":"Nova pesquisa","actions":["iniciar"]},
      {"id":"estado","type":"status"},
      {"id":"contagem","type":"stats","items":[
        {"id":"pix","label":"PIX","tone":"ok"},{"id":"site","label":"Site","tone":"info"},{"id":"sem_pag","label":"Sem pagamento","tone":"warn"},
        {"id":"total","label":"Total"},{"id":"processados","label":"Processados"},{"id":"pendentes","label":"Pendentes"},
        {"id":"chrome","label":"Chrome","format":"text"}]},
      {"id":"progresso","type":"progress","label":"Andamento"},
      {"id":"contratos","type":"table","label":"Contratos do lote","key":"item","max_rows":5000,"filter":true,"columns":[
        {"id":"item","label":"#"},{"id":"ficha","label":"Ficha"},{"id":"contrato","label":"Contrato"},
        {"id":"valor_planilha","label":"Valor planilha","format":"money"},{"id":"valor_sistema","label":"Valor sistema","format":"money"},
        {"id":"status","label":"Situação"}]},
      {"id":"log","type":"log","max_lines":500,"filter":true}
    ],
    "results": {"label":"Ver resultados","copy_header_default":false}
  },
  "settings": {
    "fields": [
      {"id":"usuario","type":"text","label":"Usuário do sistema","required":true},
      {"id":"senha","type":"secret","label":"Senha do sistema","required":true},
      {"id":"porta_cdp","type":"number","label":"Porta do Chrome (CDP)","min":1024,"max":65535,"integer":true,"default":9223},
      {"id":"fechar_chrome","type":"checkbox","label":"Fechar o Chrome ao terminar","default":false}
    ]
  }
}
```
A data e a entrada ficam sempre visíveis no topo da aba (ação `inline` no widget `execucao`): o
campo `date` mostra o calendário nativo, já preenchido com hoje, e não aceita data futura. A entrada
é a planilha CSV **ou** o texto colado, nunca os dois. Substitui a janela `Application.EscolherDataAlvo()`.

Texto colado: uma linha por contrato, na ordem **ficha, valor, contrato**, separada por TAB, `;` ou
espaços. Se a cópia quebrar linhas no meio de um contrato (ou vier uma célula por linha), o bot
reagrupa os campos de 3 em 3 nessa ordem. Só aceita o reagrupamento se todos os grupos forem válidos
e avisa na confirmação e no log.

`fechar_chrome` ligado: o bot fecha o Chrome que ele mesmo abriu quando o lote é concluído ou parado
pelo operador. Se o lote para por erro, o Chrome fica aberto para conferência.

Resultado: colunas `ficha` e `tipo` (`status_column:"tipo"`). "Copiar" sem cabeçalho reproduz o
`FICHA<TAB>TIPO` de hoje; "Copiar por status" separa PIX, SITE e SEM PAG.

Cada passo do `guide` tem no máximo 300 caracteres (seção 4). Acima disso o bloco `ui` é recusado e
a aba do bot não abre o painel.

### 11.3 bot_email (tudo numa página + editor de mensagens)
```json
{
  "id": "bot_email", "name": "Bot E-mail de Boletos", "entry": "bot.ahk", "type": "ahk", "minutes_per_item": 3,
  "ui": {
    "actions": [
      {"id":"carregar","label":"Carregar planilha","when":["idle","done","error"],
       "fields":[{"id":"arquivo","type":"file","label":"Planilha","accept":[".csv"],"required":true}]},
      {"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"]},
      {"id":"pausar","label":"Pausar","when":["running"]},
      {"id":"continuar","label":"Continuar","when":["paused"]},
      {"id":"cancelar","label":"Cancelar","style":"danger","when":["running","paused"],"confirm":"Cancelar o processamento?"}
    ],
    "toolbar": ["carregar","iniciar","pausar","continuar","cancelar"],
    "widgets": [
      {"id":"estado","type":"status"},
      {"id":"resumo","type":"stats","items":[
        {"id":"arquivo","label":"Arquivo","format":"text"},{"id":"registros","label":"Registros"},
        {"id":"ficha_atual","label":"Ficha atual","format":"text"},{"id":"etapa","label":"Etapa atual","format":"text"}]},
      {"id":"progresso","type":"progress"},
      {"id":"mensagem","type":"message_editor","label":"Mensagem do e-mail","max_length":5000},
      {"id":"fila","type":"table","label":"Planilha","key":"ficha","max_rows":2000,"filter":true,"columns":[
        {"id":"status","label":"Status","width":110,"tones":{"enviado":"ok","rascunho":"info","erro":"error","pendente":"neutral"}},
        {"id":"ficha","label":"Ficha"},{"id":"nome","label":"Nome","width":220},{"id":"email","label":"E-mail","width":220},
        {"id":"acordo","label":"Acordo"},{"id":"etapa","label":"Etapa"},{"id":"resultado","label":"Resultado","width":260}]},
      {"id":"log","type":"log","filter":true}
    ],
    "results": {"label":"Ver resultados"}
  },
  "settings": {
    "groups": [
      {"label":"Outlook","fields":["cc","modo_envio","conteudo"]},
      {"label":"Credenciais do COB","fields":["cob_usuario","cob_senha"]},
      {"label":"Finalização e limpeza","fields":["fechar_chrome","manter_chrome_erro","limpar_arquivos","limpar_falhas"]}],
    "fields": [
      {"id":"cc","type":"text","label":"Cc padrão","max_length":500},
      {"id":"modo_envio","type":"select","label":"Modo de operação","default":"rascunho",
       "options":[{"value":"rascunho","label":"Criar somente rascunhos"},{"value":"enviar","label":"Enviar automaticamente"}],
       "confirm_on":{"equals":"enviar","message":"O modo de envio automático fará o bot enviar e-mails reais. Continuar?"}},
      {"id":"conteudo","type":"select","label":"Conteúdo do e-mail","default":"ambos",
       "options":[{"value":"boleto","label":"Somente boleto"},{"value":"pix","label":"Somente Pix"},{"value":"ambos","label":"Boleto e Pix"}]},
      {"id":"cob_usuario","type":"text","label":"Usuário","required":true},
      {"id":"cob_senha","type":"secret","label":"Senha","required":true},
      {"id":"fechar_chrome","type":"checkbox","label":"Fechar o Chrome controlado pelo bot ao finalizar","default":true},
      {"id":"manter_chrome_erro","type":"checkbox","label":"Manter o Chrome aberto quando houver erros","enabled_if":{"field":"fechar_chrome","equals":true}},
      {"id":"limpar_arquivos","type":"checkbox","label":"Limpar boletos e QR Codes ao finalizar"},
      {"id":"limpar_falhas","type":"checkbox","label":"Limpar também arquivos de fichas com erro","enabled_if":{"field":"limpar_arquivos","equals":true}}
    ]
  }
}
```
A aba "Mensagens" vira o widget `mensagem` (modal "Editar mensagem"), com `{{nome}}`, `{{ficha}}`, `{{email}}`,
`{{acordo}}`, `{{vencimento}}` e `{{pix}}` vindos do bot.

### 11.4 bot_whatsapp (menu lateral)
```json
{
  "id": "bot_whatsapp", "name": "WhatsBot", "entry": "Main.ahk", "type": "ahk", "minutes_per_item": 1,
  "ui": {
    "idle_timeout_minutes": 240,
    "actions": [
      {"id":"abrir_chrome","label":"Abrir Chrome","when":["idle","done","error"]},
      {"id":"iniciar","label":"Iniciar","style":"primary","when":["idle","done"],"confirm":"Iniciar o disparo para a lista atual?"},
      {"id":"pausar","label":"Pausar","when":["running"]},
      {"id":"continuar","label":"Continuar","when":["paused"]},
      {"id":"cancelar","label":"Cancelar","style":"danger","when":["running","paused"],"confirm":"Cancelar o disparo?"},
      {"id":"adicionar_lote","label":"Adicionar lote","style":"primary","inline":true,"when":["idle","done","paused"],
       "fields":[{"id":"contatos","type":"textarea","label":"Cole os contatos (um por linha)","rows":4,"max_length":20000,"required":true}]},
      {"id":"importar_csv","label":"Importar CSV","when":["idle","done","paused"],
       "fields":[{"id":"arquivo","type":"file","label":"CSV de contatos","accept":[".csv"],"required":true}]},
      {"id":"limpar_contatos","label":"Limpar lista","style":"danger","when":["idle","done"],"confirm":"Limpar todos os contatos?"}
    ],
    "toolbar": ["abrir_chrome","iniciar","pausar","continuar","cancelar"],
    "widgets": [
      {"id":"estado","type":"status"},
      {"id":"cartoes","type":"stats","items":[
        {"id":"total","label":"Total"},{"id":"enviados","label":"Enviados","tone":"ok"},{"id":"falhas","label":"Falhas","tone":"error"},
        {"id":"pendentes","label":"Pendentes"},{"id":"decorrido","label":"Decorrido","format":"duration"},{"id":"restante","label":"Restante","format":"duration"}]},
      {"id":"progresso","type":"progress"},
      {"id":"risco","type":"text","label":"Risco"},
      {"id":"resumo_lista","type":"text"},
      {"id":"acoes_contatos","type":"actions","label":"Contatos","actions":["adicionar_lote","importar_csv","limpar_contatos"]},
      {"id":"contatos","type":"table","label":"Lista de contatos","key":"telefone","max_rows":5000,"filter":true,"columns":[
        {"id":"telefone","label":"Telefone"},{"id":"status","label":"Status","tones":{"enviado":"ok","falha":"error","pendente":"neutral"}}]},
      {"id":"mensagem","type":"message_editor","label":"Mensagem","max_length":4000,"hint":"Use {Olá|Oi|Bom dia} para variar a mensagem por contato."},
      {"id":"log","type":"log","max_lines":500,"filter":true}
    ],
    "sections": [
      {"id":"dash","label":"Dashboard","widgets":["estado","cartoes","progresso","risco","resumo_lista"]},
      {"id":"contatos_sec","label":"Contatos","widgets":["acoes_contatos","contatos"]},
      {"id":"mensagem_sec","label":"Mensagem","widgets":["mensagem"]},
      {"id":"logs","label":"Logs","widgets":["log"]}
    ],
    "results": {"label":"Ver resultados"}
  },
  "settings": {"fields":[
    {"id":"delay_min_ms","type":"number","label":"Delay mínimo (ms)","min":500,"max":600000,"integer":true,"default":8000},
    {"id":"delay_max_ms","type":"number","label":"Delay máximo (ms)","min":500,"max":600000,"integer":true,"default":15000},
    {"id":"pausa_digitar_ms","type":"number","label":"Pausa após digitar (ms)","min":0,"max":60000,"integer":true,"default":1500},
    {"id":"lote_tamanho","type":"number","label":"Pausa a cada N envios (0 = desligado)","min":0,"max":10000,"integer":true,"default":0},
    {"id":"lote_pausa_min","type":"number","label":"Duração da pausa (min)","min":0,"max":240,"integer":true,"default":10}
  ]}
}
```
A seção "Config" do bot vira o botão "Configurações" do card. "mínimo ≤ máximo" é conferido pelo bot no ACK do `config`.
A pergunta "Preset já existe. Atualizar?" sai do bot: a UI confirma antes de sobrescrever (seção 6).
