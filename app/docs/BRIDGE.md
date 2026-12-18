# Contrato da ponte UI ⇄ AutoHotkey (WebView2)

Não existe servidor HTTP. A interface (`app/web/`) roda dentro de uma janela AutoHotkey com
WebView2, servida pelo host virtual `https://orchestrator.app/` (pasta `app/web`, via
`SetVirtualHostNameToFolderMapping`). Toda comunicação passa por mensagens JSON.

As rotas, os formatos e as regras de negócio são os mesmos da versão Go. A referência completa
de payloads está em `API-referencia-go.md`. Mudanças em relação a ela:
- sem `/login`, sem token, cookie, Host, X-Orch e Origin (não há rede);
- sem SSE: os eventos são empurrados pela ponte;
- upload em base64.

O painel de bots dentro do orquestrador (abas, comandos, configuração, resultados) tem contrato próprio em
[BOT-PANEL.md](BOT-PANEL.md). As decisões estão em [adr/](adr/README.md).

## Requisição (JS → AHK)
`chrome.webview.postMessage({kind: "req", id: <número>, method: "GET"|"POST"|"PUT"|"DELETE", path: "/api/...", query: {..}, body: {..}|null})`

## Resposta (AHK → JS)
`{kind: "res", id, status: 200|201|202|400|404|409|413|422|500|503|504, body: <json>}`
Erro: `body = {"error": "mensagem em português"}`. Nas validações de campo das rotas do painel (422) o corpo
traz também `details: [{field, message}]`. O cliente JS rejeita a Promise se `status >= 400`
e usa um timeout de 15 s por requisição.

## Evento (AHK → JS)
`{kind: "event", type: "logs"|"execution"|"progress"|"alert"|"chain"|"system"|"panel", data: ...}`
- `logs`: lote com até ~300 ms de atraso e até 200 itens por mensagem, `data: [LogEntry, ...]`. O cliente JS
  expande o lote e o entrega aos assinantes como eventos `log` individuais (o AHK nunca envia `type:"log"`).
- `system`: enviado quando a lista de bots é atualizada e quando ajustes de bot ou do sistema mudam.
- `panel`: estado ao vivo da aba de um bot, em lote a cada ~300 ms por painel,
  `data: {bot_id, execution_id, seq_from, seq_to, resync?, ops: [...]}`. Traz **dado real, sem máscara**
  (ver "Exceção de privacidade" abaixo). Formato das operações em [BOT-PANEL.md](BOT-PANEL.md#7-evento-panel-e-panelstore).

## Validação das mensagens
- Mensagens com mais de 16 MB (`StrLen`) são rejeitadas antes de analisar. Se o `id` puder ser extraído, a resposta é 400.
- JSON inválido com `id` extraível também recebe 400; sem `id`, a mensagem é ignorada.
- O host (`Orchestrator.ahk`) só aceita mensagens cuja origem comece com `https://orchestrator.app/`, cancela
  navegação para qualquer outro host e não abre janelas novas.

## Rotas
Iguais a `API-referencia-go.md`: overview, bots (start/stop/restart/settings/refresh), executions,
logs (`since`), alerts (ack/ack-all), chains (CRUD/run), chain-runs, handoff (list/move), system,
system/settings e shutdown.
- `POST /api/handoff/{bot}/upload`: body `{name, base64}`, com limite de 10 MB depois de decodificado. `SafeName` e escrita atômica continuam obrigatórios.
- `POST /api/shutdown`: para todos os bots (Job Object) e encerra o script.
- `POST /api/window/hide`: esconde a janela na bandeja. Os bots continuam rodando.
- `GET /api/window/theme` → `{theme}` e `PUT /api/window/theme` com `{theme: "light"|"dark"|"system", effective: "light"|"dark"}` (422 se inválido).
  - O tema é salvo em `data\ui_prefs.json`, porque o perfil do WebView2 é apagado a cada abertura.
  - A barra de título do Windows é pintada no tema efetivo (DWM immersive dark mode).
  - Ao abrir, o host injeta `window.__orchTheme` antes do primeiro script da página e pinta a janela antes de mostrá-la, para não piscar em branco.
- `GET /api/system`: além dos campos antigos (`version`, `started_at`, `uptime_seconds`, `ahk_found`, `ahk_name`, `bots`, `running`, `detail_retention_hours`, `stats_days`, `inbox_retention_days`, `hourly_cost`, `persist_error`, `config_warning`), traz `ahk_version`, `ahk_installed`, `webview2_version` e `memory_mb` (do processo AHK).

### Rotas do painel de bots
Detalhes, corpos e status em [BOT-PANEL.md](BOT-PANEL.md#5-rotas-novas):
- `POST /api/bots/{id}/commands` — envia uma ação ao bot pelo stdin; responde com o `ORCH_ACK` (504 sem resposta em 10 s).
- `GET /api/bots/{id}/panel` e `DELETE /api/bots/{id}/panel` — foto completa do painel / fechar a aba.
- `POST /api/bots/{id}/prompts/{prompt_id}` — responde uma confirmação pedida pelo bot.
- `GET /api/bots/{id}/config` e `PUT /api/bots/{id}/config` — configuração do bot (segredos só como `has_value`).
  `/settings` continua sendo ganho e tempo limite.
- `POST /api/clipboard` — copia texto para a área de transferência do Windows (`A_Clipboard`), sem registrar.
- Mudanças: `GET /api/bots` ganha `protocol`, `ui`, `ui_error`, `has_settings`, `config_missing` e `panel_open`;
  `start` responde 422 se faltar configuração obrigatória; `stop` manda `shutdown` antes de forçar em bots de protocolo 2;
  bot com `ui` não entra em cadeia (422).

## Janela
- Fechar a janela (X) esconde na bandeja quando há bots rodando. Sem bots rodando, pergunta se quer encerrar.
- Menu da bandeja: Abrir, Encerrar.
- `#SingleInstance`: a segunda execução só traz a janela existente para a frente.

## Regras que continuam valendo
- Dados pessoais mascarados antes de qualquer gravação ou envio à UI (`redact`), **exceto** o painel ao vivo (abaixo).
- Retenção: 24 h para detalhes, 7 dias para resumos diários e 7 dias para a inbox. A inbox guarda 7 dias de propósito:
  são entradas de trabalho ainda não processadas (decisão do coordenador). Os valores do `config` são limitados a
  detalhes 1 a 24 h, resumos 1 a 7 dias e inbox 1 a 7 dias; fora da faixa, o valor é ajustado e `config_warning` informa.
- Nomes de arquivos das pastas de troca podem ter dado pessoal: a listagem devolve `display` (mascarado, para exibir)
  e `name` (real, para o `move`). A UI mostra `display`.
- Log técnico: `data\orchestrator-AAAAMMDD.log` (mascarado, 1 MB por arquivo), apagado após 24 h na inicialização
  e na manutenção periódica.
- Ganho medido (itens × minutos por item) e estimado (minutos por execução com sucesso). Sem configuração, o ganho é 0.
- Os bots rodam num Job Object (KILL_ON_JOB_CLOSE): criados suspensos, atribuídos ao job e só então retomados.
  Há um Job por execução, fechado ao final dela (mata filhos esquecidos). A versão Go usava um Job global.
- O protocolo de stdout é `ORCH_*`, compatível com `bots/_sdk/orchestrator_sdk.ahk`. Bots de protocolo 2
  (com `ui`/`settings` no `bot.json`) também recebem comandos JSON pelo stdin.

## Exceção de privacidade: painel ao vivo
Decisão aprovada pelo usuário ([ADR 0008](adr/0008-excecao-de-privacidade-do-painel.md)), que altera a ADR 0003 só neste ponto.
- O que vem de `ORCH_UI`, `ORCH_RESULT`, `ORCH_PROMPT` e `ORCH_ACK`, os argumentos de comandos, a prévia de
  mensagem, as respostas de `GET /api/bots/{id}/panel`, o evento `panel` e o texto de `POST /api/clipboard`
  vão **sem máscara**: a aba precisa mostrar e copiar o dado real.
- Esse dado fica **só em memória** (`PanelStore` por execução e a página), com limite de 8 MB por painel e 32 MB no total,
  e é descartado ao fechar a aba, ao reiniciar o orquestrador ou com 24 h.
- Ele **nunca** vai para o Store (logs, estado, execuções), para o log técnico, para a nota da execução, para alertas,
  para o evento `logs` nem para `localStorage`/`sessionStorage`. Linha inválida desses tipos é descartada sem registrar o conteúdo.
- `ORCH_LOG`, texto solto, `ORCH_STATE_SET` e `ORCH_DONE` continuam mascarados e gravados como antes.
- Segredos de configuração ficam no Windows Credential Manager (DPAPI como alternativa) e a UI só recebe `{"has_value": true|false}`.

## Desvios do contrato original (Go)
- Confirmar um alerta inexistente (`ack`) responde 200 (como na versão Go), não 404.
- `POST /api/bots/{id}/restart` é assíncrono: responde quando o novo processo inicia e devolve 504 se o antigo não parar em 8 s.
- Não existe `ORCHESTRATOR_API` (não há servidor HTTP); os bots falam pelo stdout `ORCH_*` e, no protocolo 2, recebem comandos pelo stdin.
- Um Job Object por execução (e não um global): parar um bot não afeta os outros, e o job fecha junto com a execução.
- Painel de bots, stdin, configuração por bot e área de transferência não existem na versão Go (ver BOT-PANEL.md).
