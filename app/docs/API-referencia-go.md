# API HTTP do Orchestrator (contrato entre servidor e interface)

Servidor: `http://127.0.0.1:8471` (porta em `config/orchestrator.json`). Escuta **só** em 127.0.0.1.
Respostas JSON. Erro: status 4xx/5xx com `{"error": "mensagem em português"}`.
Datas em RFC 3339. Durações em milissegundos. Tipos Go de referência: `internal/store/types.go`,
`internal/bots/discovery.go` (Bot, Settings), `internal/web/overview.go` (Overview), `internal/chains/chains.go` (Chain),
`internal/handoff/handoff.go` (Summary).

## Autenticação de sessão
A cada início o orquestrador gera um token (32 bytes aleatórios do `crypto/rand`, em hexadecimal) e o grava em
`data/session.token` (porta em `data/session.port`), ambos com permissão 0600; os arquivos são apagados ao encerrar.
- `GET /login?t=<token>`: compara o token em tempo constante; se válido, define o cookie `orch_session`
  (`HttpOnly; SameSite=Strict; Path=/`) com um **id de sessão aleatório** (32 bytes, hex), distinto do token e guardado só em memória
  no servidor (até 64 sessões; some quando o orquestrador fecha). O token nunca vai para o cookie e responde **303** para `/`. Token ausente ou inválido: **401**.
  É esse endereço (`http://127.0.0.1:<porta>/login?t=<token>`) que o Edge `--app` abre.
- Toda rota `/api/*` exige o cookie `orch_session` com um id de sessão emitido pelo `/login` **ou** `Authorization: Bearer <token>` (usado pelo `encerrar.bat` e por scripts). Sem credencial
  (ou com credencial errada): **401** `{"error": "..."}`. Isso vale também para rotas `/api/*` inexistentes.
  O token **nunca** é aceito na query de `/api/*`.
- Arquivos estáticos (`/`, `/app.js`...) e `/login` são públicos.
- A segunda instância do orquestrador lê `session.token`/`session.port`, confirma com `GET /api/system` (Bearer; a resposta precisa ser JSON com `version` e `started_at`) e só
  abre o login na janela da primeira; sem a confirmação, a porta é tratada como "em uso por outro programa".
- A checagem de `X-Orch`/`Origin` continua valendo para POST/PUT/DELETE mesmo com Bearer.

## Regras de segurança (middleware)
- `Host` precisa ser `127.0.0.1:<porta>` ou `localhost:<porta>`; senão 421/403 (anti DNS rebinding).
- Todo método diferente de GET/HEAD exige o cabeçalho `X-Orch: 1`; se houver `Origin`, ele precisa ser
  `http://127.0.0.1:<porta>` ou `http://localhost:<porta>`. Senão 403 (anti CSRF).
- Corpo JSON até 1 MB (`http.MaxBytesReader`), campos desconhecidos rejeitados. Upload até 20 MB.
- Cabeçalhos em toda resposta: `Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
  `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`; `/api/*` com `Cache-Control: no-store`.
- Nenhuma rota devolve conteúdo de arquivo de bot nem caminhos absolutos fora do necessário.

## Códigos de erro
| Status | Quando |
|---|---|
| 400 | JSON inválido, parâmetro fora do intervalo, cadeia inválida (nome, nº de passos, bot inexistente) |
| 401 | Sem sessão válida (ver Autenticação) |
| 403 | `X-Orch` ausente ou `Origin` não permitido |
| 404 | Bot, cadeia, alerta ou arquivo inexistente |
| 409 | Bot já rodando / não está rodando; cadeia já rodando; nome de cadeia duplicado (sem diferenciar maiúsculas); arquivo com esse nome já existe (upload ou `move`, nunca sobrescreve) |
| 413 | Corpo ou upload grande demais |
| 421 | `Host` não permitido |
| 422 | O bot não pôde iniciar por falta de infraestrutura (ex.: AutoHotkey não encontrado, arquivo do bot ausente); `error` traz a causa, sem caminhos absolutos |
| 500 | Erro interno (detalhes só em `logs/orchestrator.log`) |
| 503 | Orquestrador encerrando (não aceita novas execuções/cadeias) ou limite de 10 abas com `/api/events` |
| 504 | `restart`: o bot não fechou a tempo |

## Rotas
| Método | Rota | Corpo / query | Resposta |
|---|---|---|---|
| GET | `/api/overview` | `?days=7` (1–7) | `Overview` |
| GET | `/api/bots` | | `[BotView]` |
| POST | `/api/bots/refresh` | | `[BotView]` |
| POST | `/api/bots/{id}/start` | | `{execution}` (409 se já rodando; 422 se não pôde iniciar) |
| POST | `/api/bots/{id}/stop` | | `{ok:true}` (409 se não rodando) |
| POST | `/api/bots/{id}/restart` | | `{execution}` |
| PUT | `/api/bots/{id}/settings` | `Settings` `{minutes_saved?, minutes_per_item?, timeout_seconds?}` | `BotView` |
| GET | `/api/executions` | `?bot=&limit=` | `[Execution]` mais recentes primeiro |
| GET | `/api/logs` | `?bot=&execution=&level=&q=&since=<id>&limit=` | `[LogEntry]` ordem cronológica |
| GET | `/api/events` | | SSE (ver abaixo) |
| GET | `/api/alerts` | | `[Alert]` mais recentes primeiro |
| POST | `/api/alerts/{id}/ack` | | `{ok:true}` |
| POST | `/api/alerts/ack-all` | | `{ok:true}` |
| GET | `/api/chains` | | `[Chain]` |
| POST | `/api/chains` | `Chain` sem id | `Chain` |
| PUT | `/api/chains/{id}` | `Chain` | `Chain` |
| DELETE | `/api/chains/{id}` | | `{ok:true}` |
| POST | `/api/chains/{id}/run` | | `ChainRun` |
| GET | `/api/chain-runs` | `?chain=&limit=` | `[ChainRun]` |
| GET | `/api/handoff/{bot}` | | `[Summary]` (inbox, outbox, done, error; até 50 arquivos cada; só nome/tamanho/data) |
| POST | `/api/handoff/{bot}/upload` | multipart, campo `file` | `{name, size}` → vai para a inbox |
| POST | `/api/handoff/{bot}/move` | `{from, to, name}` | `{ok:true}` (ex.: error → inbox para reprocessar) |
| GET | `/api/system` | | `SystemInfo` |
| PUT | `/api/system/settings` | `{hourly_cost}` (R$/hora, ≥ 0) | `SystemInfo` |
| POST | `/api/shutdown` | | 202 `{ok:true}`; para os bots e encerra o processo |

### BotView
`Bot` (sem `command`; `path` reduzido ao nome da pasta) +
`running bool`, `current *Execution` (com itens ao vivo), `last *Execution`, `last_beat *time`,
`week {runs, success_rate, minutes, gain_mode}` (dos últimos 7 dias; `gain_mode` como em Overview).

`timeout_seconds`: **0 = sem limite**. Em `PUT .../settings` vale de 0 a 604800 (7 dias); negativo ou maior = 400.

### Overview
`{days:[{day, ...DayStat}], today, previous_avg, week, gain_mode, hourly_cost, bots:[BotGain], insights}`.
`DayStat` = `{runs, success, failed, timeout, stopped, interrupted, items, items_failed, minutes_measured, minutes_estimated, runtime_ms}`;
`previous_avg` é a média por dia dos dias anteriores ao de hoje (inclui `interrupted`).
`BotGain` = `{id, name, week, today, success_rate, avg_runtime_ms, minutes_per_item, minutes_saved, trend, gain_mode}`.
`gain_mode` (substitui o antigo `measured bool`), calculado sobre `week`:
`"medido"` (só `minutes_measured` > 0), `"estimado"` (só `minutes_estimated` > 0), `"misto"` (os dois) ou `""` (sem ganho).
Os minutos da semana estão em `week.minutes_measured` e `week.minutes_estimated`.

### SystemInfo
`{version, started_at, uptime_seconds, ahk_found bool, ahk_name, bots, running, detail_retention_hours, stats_days, hourly_cost, memory_mb,
inbox_retention_days, persist_error, config_warning}`
- `persist_error`: texto da última falha ao gravar dados em disco; `""` = tudo gravado.
- `inbox_retention_days`: por quantos dias um arquivo esquecido na inbox é mantido (as outras pastas seguem `detail_retention_hours`).
- `config_warning`: `""` ou aviso de que `config/orchestrator.json` foi ignorado (valores padrão em uso).

### SSE `/api/events`
`data: {"type": <tipo>, "data": <obj>}` por evento. Tipos: `log` (LogEntry), `execution` (Execution — início/fim),
`progress` `{bot_id, execution_id, items, items_failed}`, `alert` (Alert), `chain` (ChainRun).
Os eventos `execution` e `alert` carregam o valor **já guardado pelo store** (com a máscara de dados pessoais aplicada, por exemplo na `note` vinda de `ORCH_DONE`), nunca o texto bruto do bot.
Ids de cadeia (`c` + 10 hex) e de execução de cadeia (`r` + 10 hex) são aleatórios (`crypto/rand`).
Comentário `: ping` a cada 20 s. O cliente reconecta sozinho (EventSource). Máximo de 10 conexões simultâneas (a 11ª recebe 503);
cada escrita tem prazo de 10 s: cliente que não lê é desconectado.

## Protocolo dos bots (stdout)
`ORCH_LOG <NIVEL> <msg>` · `ORCH_HEARTBEAT` · `ORCH_ITEMS <n>` · `ORCH_ITEMS_FAILED <n>` ·
`ORCH_DONE [success|failed] [msg]` · `ORCH_STATE_SET {"key":..,"value":..}`. Qualquer outra linha vira log.
- `ORCH_DONE` tem precedência sobre o código de saída: `success`/`ok`/sem status = sucesso; `failed`/`falha`/`erro` = falha.
- `ORCH_ITEMS`/`ORCH_ITEMS_FAILED`: até 1.000.000 por linha (valor maior, negativo ou não numérico vira log WARN) e teto de 10.000.000 por execução.
- Cada linha de saída é lida inteira (até 64 KB; o excesso da mesma linha é descartado) antes de interpretar.
- Até 20.000 linhas de texto por execução; depois vem um WARN "limite de logs atingido" e o texto é descartado (`ORCH_*` continuam valendo).
- `ORCH_STATE_SET` inválido ou acima dos limites do store gera um log WARN e não derruba a execução.
- O estado dos bots (`ORCH_STATE_SET`) expira em 24 h após a última escrita da chave. Strings e números passam pela máscara de dados pessoais; o valor sob chave sensível (senha, token, secret, chave, api key, cpf, cnpj, cartão, credencial, cookie) vira `"[segredo]"`.
Variáveis: `ORCHESTRATOR_BOT_ID, _EXECUTION_ID, _CHAIN_RUN_ID, _API, _ROOT, _INPUT_DIR, _OUTPUT_DIR, _DONE_DIR, _ERROR_DIR`.
Ganho: se o bot tem `minutes_per_item` > 0, vale **só o medido** (`itens × minutos_por_item`; sem itens = 0, não cai no estimado);
sem `minutes_per_item`, vale o estimado (`minutes_saved` por execução com sucesso, se > 0).
Tempo limite (`timeout_seconds`): 0 = sem limite. No Windows os bots são criados suspensos, presos a um Job Object e só então retomados (morrem se o orquestrador cair; se o job falhar, o bot roda mesmo assim e um WARN é registrado).
O programa de `command` com caminho relativo (`bin/x.exe`) precisa ficar dentro da pasta do bot (`..` é recusado); nome simples (`python`) é resolvido pelo PATH. Bots `.bat` com `& | < > ^ % !` no caminho são recusados.
Ordem de busca do AutoHotkey: `tools\ahk\AutoHotkey64/AutoHotkey/AutoHotkey32.exe`, instalações v2 (`ahk_caminhos`), `tools\ahk\AutoHotkeyUX.exe`, PATH.

## Encerramento e limpeza
Ordem: cadeias deixam de iniciar passos → bots recebem pedido de parada (forçado após ~3 s) → espera (até 10 s) → servidor HTTP → gravação final dos dados.
Limpeza ao iniciar e a cada 15 min: detalhes do store (`retencao_detalhes_horas`) e arquivos de `outbox/done/error` por esse prazo; `inbox` por `retencao_inbox_dias`.
Log do orquestrador (`logs/orchestrator.log`): permissões 0600/0700, cada linha passa pela máscara de dados pessoais e a retenção é de 24 h
(o arquivo gira a cada 12 h ou 5 MB; a cópia `.1` é apagada após 12 h; um log parado há mais de 24 h é descartado ao iniciar).
Perfil da janela (`data/janela`, do Edge `--app`): apagado ao iniciar (a instância é a única) e ao encerrar, em best-effort (o Edge pode segurar arquivos).
`encerrar.bat` só usa `session.port`/`session.token` se tiverem formato válido (porta numérica, token de 64 hex); senão cai no `taskkill`.
Flags do executável: `-root`, `-no-window`, `-port` (sobrepõe `porta`).
