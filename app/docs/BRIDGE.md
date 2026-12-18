# Contrato da ponte UI ⇄ AutoHotkey (WebView2)

Não existe servidor HTTP. A interface (`app/web/`) roda dentro de uma janela AutoHotkey com
WebView2, servida pelo host virtual `https://orchestrator.app/` (pasta `app/web`, via
`SetVirtualHostNameToFolderMapping`). Toda comunicação passa por mensagens JSON.

As rotas, os formatos e as regras de negócio são os mesmos da versão Go. A referência completa
de payloads está em `API-referencia-go.md`. Mudanças em relação a ela:
- sem `/login`, sem token, cookie, Host, X-Orch e Origin (não há rede);
- sem SSE: os eventos são empurrados pela ponte;
- upload em base64.

## Requisição (JS → AHK)
`chrome.webview.postMessage({kind: "req", id: <número>, method: "GET"|"POST"|"PUT"|"DELETE", path: "/api/...", query: {..}, body: {..}|null})`

## Resposta (AHK → JS)
`{kind: "res", id, status: 200|201|202|400|404|409|413|422|500|503, body: <json>}`
Erro: `body = {"error": "mensagem em português"}`. O cliente JS rejeita a Promise se `status >= 400`
e usa um timeout de 15 s por requisição.

## Evento (AHK → JS)
`{kind: "event", type: "logs"|"execution"|"progress"|"alert"|"chain"|"system", data: ...}`
- `logs`: lote com até ~300 ms de atraso e até 200 itens por mensagem, `data: [LogEntry, ...]`. O cliente JS
  expande o lote e o entrega aos assinantes como eventos `log` individuais (o AHK nunca envia `type:"log"`).
- `system`: enviado quando a lista de bots é atualizada e quando ajustes de bot ou do sistema mudam.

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

## Janela
- Fechar a janela (X) esconde na bandeja quando há bots rodando. Sem bots rodando, pergunta se quer encerrar.
- Menu da bandeja: Abrir, Encerrar.
- `#SingleInstance`: a segunda execução só traz a janela existente para a frente.

## Regras que continuam valendo
- Dados pessoais mascarados antes de qualquer gravação ou envio à UI (`redact`).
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
- O protocolo de stdout é `ORCH_*`, compatível com `bots/_sdk/orchestrator_sdk.ahk`.

## Desvios do contrato original (Go)
- Confirmar um alerta inexistente (`ack`) responde 200 (como na versão Go), não 404.
- `POST /api/bots/{id}/restart` é assíncrono: responde quando o novo processo inicia e devolve 504 se o antigo não parar em 8 s.
- Não existe `ORCHESTRATOR_API` (não há servidor HTTP); os bots falam só pelo stdout `ORCH_*`.
- Um Job Object por execução (e não um global): parar um bot não afeta os outros, e o job fecha junto com a execução.
