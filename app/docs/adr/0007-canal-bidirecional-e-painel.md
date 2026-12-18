# ADR 0007: Canal bidirecional por stdin e painel de bot desenhado por esquema

- **Status:** aceita
- **Data:** 2026-12-18
- **Contrato:** [BOT-PANEL.md](../BOT-PANEL.md)

## Contexto

Os bots (Planetun, PIX, E-mail, WhatsApp) têm janelas próprias em AutoHotkey, com botões, contadores, planilha
e menus. O operador quer controlar tudo de dentro do orquestrador, em abas, e tirar a interface dos bots.
Hoje a conversa é de mão única: o bot escreve `ORCH_*` no stdout e o orquestrador só lê. A máquina é
corporativa: nada de `.exe` novo, Python ou serviço de rede. O host é uma thread só (AHK v2) e não pode travar.
O repositório é público e os bots são privados: o orquestrador não pode trazer código específico de cada bot.

## Decisão

1. **Orquestrador → bot por pipe anônimo no stdin**, uma linha JSON por comando
   (`action`, `config`, `prompt_reply`, `ping`, `shutdown`). Ponta do host não herdável e `PIPE_NOWAIT`,
   fila limitada (64 comandos / 256 KB), escrita parcial retomada no `Pump`. O SDK lê sem bloquear
   (`PeekNamedPipe` + `ReadFile`) num `SetTimer` de ~100 ms.
2. **Bot → orquestrador pelos mesmos `ORCH_*` do stdout**, com quatro tipos novos: `ORCH_UI` (estado do painel),
   `ORCH_ACK` (resposta a comando, com `data` opcional), `ORCH_PROMPT` (confirmação) e `ORCH_RESULT` (tabelas em partes).
3. **Painel desenhado por esquema.** O `bot.json` declara `ui` (ações, barra, widgets, seções, resultados) e
   `settings` (campos de configuração). A UI tem um renderizador genérico (só `textContent`). O host valida o
   esquema na descoberta e usa as ações como lista branca de comandos e argumentos.
4. **Sessão = execução.** Uma execução atende vários lotes; a aba fica até o operador fechar. Ociosidade
   configurável (padrão 120 min) e teto de 24 h encerram com `shutdown`. Heartbeat automático no SDK v2.
5. **Editor de mensagens: dados e prévia são do bot.** Modelos e variáveis chegam por `ORCH_UI set`;
   salvar/excluir/usar/prévia são ações geradas pelo widget; a prévia volta no `data` do ACK.
6. **Configuração pelo orquestrador**: `GET/PUT /api/bots/{id}/config`, valores em `data\bot_config\<id>.json`,
   segredos no Windows Credential Manager (DPAPI como alternativa), entregues ao bot só pelo stdin.
7. Protocolo 2 só para bots com `ui`/`settings`. Bots antigos não mudam. Bots com `ui` não entram em cadeias.

## Alternativas consideradas

### Alternativa 1: Arquivos de comando/estado em disco (pasta vigiada)
- **Prós:** simples nos dois lados; o Planetun já escreve um JSON de status em `Documentos`.
- **Contras:** dado real dos clientes iria para o disco; latência de polling; limpeza e corrida de escrita.
- **Por que não:** contraria a privacidade (ADR 0003/0008) e é mais lento que o pipe que já existe.

### Alternativa 2: `WM_COPYDATA` / mensagens de janela
- **Prós:** nativo do AHK, sem pipe novo.
- **Contras:** exige janela oculta em cada bot, depende de achar o HWND certo, mensagens síncronas podem travar
  o host (`SendMessage`), e não serve para bots que não são AHK.
- **Por que não:** risco de bloquear a thread única e acoplamento à janela.

### Alternativa 3: Servidor local (HTTP/WebSocket ou named pipe com servidor)
- **Prós:** protocolo rico, bidirecional de verdade.
- **Contras:** serviço de rede é proibido na máquina; named pipe nomeado abre superfície para outros processos
  do usuário; mais código para autenticar.
- **Por que não:** restrição corporativa e superfície de ataque maior que um pipe anônimo herdado.

### Alternativa 4 (UI): JavaScript específico por bot
- **Prós:** liberdade total de layout.
- **Contras:** código privado no repositório público ou servido ao WebView a partir de `bots\`; risco de XSS;
  cada bot vira um projeto de front-end.
- **Por que não:** o esquema cobre os quatro bots (conferido nas janelas atuais) e mantém o host como juiz do que pode ser executado.

### Alternativa 5 (prévia): substituir `{var}` na UI
- **Prós:** prévia instantânea, sem ida e volta.
- **Contras:** duplica regras que o bot já tem (variável obrigatória, `{{pix}}` uma vez, limite de 5000);
  não entende spintax do WhatsApp; cada sintaxe nova exige mudança na UI.
- **Por que não:** a ida e volta pelo stdin custa ~100–300 ms, aceitável com debounce de 500 ms.

## Consequências

### Positivas
- Um canal só (o pipe que o runner já lê) e nenhum processo ou serviço novo.
- O host decide o que pode ser executado (lista branca + validação de argumentos + `when` por estado).
- Bots novos ganham painel só com `bot.json` e o SDK v2; o repositório público não recebe código dos bots.
- O operador fica numa janela só, com várias abas de bots ao mesmo tempo.

### Negativas
- O SDK precisa de leitor JSON, timer de stdin e disciplina de não travar (handler longo atrasa o ACK).
- O esquema limita o layout: o que não couber em `status/stats/progress/text/table/log/actions/message_editor`
  exige estender o contrato.
- Bots de janela perdem a operação isolada (decisão aceita pelo usuário).

### Riscos
- **Host bloquear na escrita** → `PIPE_NOWAIT`, fila limitada e 503 quando cheia; testes com bot que não lê o stdin.
- **Herança de handle errada** (bot segura a ponta de escrita ou herda o pipe de outro bot) → ponta do host não
  herdável e handles do filho fechados logo após `CreateProcessW` (a thread é única, sem corrida).
- **Bot travado num handler** → ACK com tempo limite de 10 s (504) e padrão `OrchDefer` documentado no SDK.
- **Esquema malicioso ou quebrado** → validação estrita na descoberta, limites numéricos, sem regex nem HTML.
