# Orchestrator

Painel local para rodar e acompanhar bots de automação (AutoHotkey) no Windows, com medição real do tempo que eles poupam.
Um único `orchestrator.exe`, escrito em Go só com a biblioteca padrão, sem Python, sem Node e sem instalação.

## O problema

Em um ambiente corporativo, vários bots rodam em paralelo: um lê e-mails, outro processa pagamentos, outro
envia mensagens. Sem um painel, cada um é uma janela ou um script solto. Não se sabe se rodou, quantos itens
processou, se falhou, nem quanto tempo de trabalho humano ele economiza de fato. Além disso, esses bots lidam com
dados de pessoas, e logs descuidados viram vazamento.

O Orchestrator resolve isso com:
- um único lugar para iniciar, parar e acompanhar cada bot;
- medição do ganho a partir do que o bot realmente processou;
- um protocolo simples (linhas no stdout) que qualquer script AutoHotkey consegue falar;
- privacidade por padrão.

## Destaques

- **Ganho medido, não só estimado.** Se o bot informa quantos itens processou (`ORCH_ITEMS`) e quanto tempo cada item
  economiza, o ganho é `itens × minutos por item`. Sem essa informação, vale a estimativa por execução com sucesso.
  A tela mostra os dois separados e marca o modo de cada bot (`medido`, `estimado`, `misto`).
- **Privacidade por padrão.** Texto vindo dos bots é mascarado antes de ser gravado (e-mail, CPF/CNPJ, telefone, cartão,
  valores em reais, senhas, tokens e chaves). Detalhes ficam 24 h; resumos e a inbox ficam 7 dias. Veja [Privacidade e segurança](#privacidade-e-segurança).
- **Um único `.exe`, sem instalação.** A interface web está embutida no executável e abre numa janela do Edge
  (modo `--app`), sem barra de endereço.
- **Tempo real via SSE.** Logs, progresso, início e fim de execução e alertas chegam à tela por Server-Sent Events,
  sem recarregar a página.
- **Segurança de uma API local.** Escuta só em `127.0.0.1`, com token de sessão, cookie separado, proteção contra CSRF e DNS rebinding.

## Como usar (operador)

1. Copie a pasta do projeto para a máquina (o `orchestrator.exe` precisa estar junto de `bots/`, `config/` e `start.bat`).
2. Dê duplo clique em `start.bat` (ou no próprio `orchestrator.exe`). A janela do Orchestrator abre no Edge.
3. Para encerrar, use o botão **Encerrar orquestrador** na tela Sistema ou rode `encerrar.bat`. O `encerrar.bat` pede o
   encerramento pela API com o token da sessão e, se não conseguir, força o fim com `taskkill`.

Telas (menu lateral):

| Tela | Para que serve |
|------|----------------|
| Painel | Resumo do dia e da semana, ganho medido x estimado por bot, gráficos |
| Bots | Lista dos bots descobertos, botões de iniciar, parar e reiniciar, ajuste de minutos por item e tempo limite |
| Logs | Logs ao vivo com filtro por bot, nível e texto |
| Histórico | Execuções recentes com resultado, itens processados e duração |
| Cadeias | Sequências de bots que rodam um após o outro, com histórico de execuções |
| Pastas | Pastas `inbox`, `outbox`, `done` e `error` de cada bot, com upload e reprocessamento |
| Alertas | Falhas e avisos, com reconhecimento individual ou em lote |
| Sistema | Versão, tempo ligado, AutoHotkey encontrado, custo por hora e encerramento |

Opções de linha de comando do executável (úteis para teste):

```text
orchestrator.exe [-root <pasta>] [-port <porta>] [-no-window]
```

- `-root`: pasta do orquestrador (padrão: a pasta do executável).
- `-port`: porta local (sobrepõe `porta` do `config/orchestrator.json`).
- `-no-window`: não abre a janela; use o endereço impresso no log, com o token (ver `data/session.token`).

## Como cadastrar um bot

Um bot é uma pasta dentro de `bots/` com um script AutoHotkey v2. O `bot.json` é opcional: sem ele, o orquestrador
usa o nome da pasta e escolhe o script principal (`bot.ahk`/`main.ahk` ou o `.ahk` que parece executável, não uma biblioteca).
A pasta é descoberta sozinha em até 30 segundos. Pastas que começam com `_` (como `_sdk` e `_exemplos`) são ignoradas.

Passo a passo:

1. Copie `bots/_exemplos/exemplo_bot` para `bots/meu_bot`.
2. Ajuste o `bot.json`:

```json
{
  "id": "meu_bot",
  "name": "Meu bot",
  "description": "Processa arquivos .txt da inbox e grava um resumo na outbox.",
  "entry": "bot.ahk",
  "type": "ahk",
  "estimated_minutes_saved": 5,
  "minutes_per_item": 2,
  "timeout_seconds": 300,
  "close_on_done": true
}
```

| Campo | Obrigatório | Significado |
|-------|-------------|-------------|
| `id` | sim | identificador único, sem espaços |
| `name` / `description` | não | texto exibido |
| `entry` | sim (salvo com `command`) | script principal |
| `type` | sim | `"ahk"` |
| `estimated_minutes_saved` | não | minutos poupados por execução com sucesso (estimado) |
| `minutes_per_item` | não | minutos poupados por item processado (medido); pode ser ajustado na tela Bots |
| `timeout_seconds` | não | tempo máximo; `0` = sem limite; máximo 604800 (7 dias) |
| `close_on_done` | não | `true` = o orquestrador fecha o bot ao receber `ORCH_DONE` |
| `command` | não | comando completo, no lugar de `entry`/`type` |

3. No topo do `bot.ahk`, inclua o SDK (ajuste o caminho conforme a profundidade da pasta):

```ahk
#Requires AutoHotkey v2.0
#Include "..\_sdk\orchestrator_sdk.ahk"

OrchInfo("Iniciando")
for caminho in OrchInputFiles("*.csv") {
    ; ... processa o arquivo ...
    OrchItems(1)
    OrchMarkDone(caminho)
}
OrchDone(true, "Concluído")
```

O SDK faz o protocolo por você. Se o bot for rodado fora do orquestrador, as pastas de arquivos viram subpastas ao lado do script.

### Protocolo `ORCH_*` (stdout)

Qualquer linha que o bot escreve no stdout é lida pelo orquestrador. Linhas `ORCH_*` têm significado; as demais viram log.

| Linha | SDK | Efeito |
|-------|-----|--------|
| `ORCH_LOG <NIVEL> <texto>` | `OrchInfo`, `OrchWarn`, `OrchError` | log com nível |
| `ORCH_HEARTBEAT` | `OrchHeartbeat()` | prova que o bot está vivo (tolerância de 180 s) |
| `ORCH_ITEMS <n>` | `OrchItems(n)` | itens processados com sucesso |
| `ORCH_ITEMS_FAILED <n>` | `OrchItemsFailed(n)` | itens que falharam |
| `ORCH_DONE success\|failed [msg]` | `OrchDone(ok, msg)` | fim do bot; tem precedência sobre o código de saída |
| `ORCH_STATE_SET {"key":..,"value":..}` | `OrchStateSet(chave, valor)` | estado guardado por 24 h (valores passam pela máscara; chaves sensíveis viram `[segredo]`) |

Variáveis de ambiente que o orquestrador passa ao bot: `ORCHESTRATOR_BOT_ID`, `ORCHESTRATOR_EXECUTION_ID`,
`ORCHESTRATOR_CHAIN_RUN_ID`, `ORCHESTRATOR_API`, `ORCHESTRATOR_ROOT`, `ORCHESTRATOR_INPUT_DIR`,
`ORCHESTRATOR_OUTPUT_DIR`, `ORCHESTRATOR_DONE_DIR` e `ORCHESTRATOR_ERROR_DIR`.

Bots que ficam com janela aberta e não terminam sozinhos precisam chamar `OrchDone()` ao concluir, senão o
orquestrador os considera rodando até o tempo limite.

Limites: até 20.000 linhas de texto por execução (depois disso vem um aviso e o texto é descartado, mas `ORCH_*` continua valendo);
cada linha é lida até 64 KB; `ORCH_ITEMS` aceita até 1.000.000 por linha e 10.000.000 por execução.

## Como o ganho é calculado

- Se o bot tem `minutes_per_item` maior que zero, vale **só o medido**: `itens × minutos_por_item`.
  Sem itens informados, o ganho é zero (não cai na estimativa).
- Se não tem `minutes_per_item`, vale **o estimado**: `estimated_minutes_saved` por execução com sucesso.
- `gain_mode` (na visão de cada bot) é `medido`, `estimado`, `misto` (os dois) ou vazio (sem ganho), calculado sobre a semana.
- O painel mostra o dia, a semana e a média dos dias anteriores (`previous_avg`), para comparar o hoje com o padrão.
- Com `valor_hora_reais` configurado (tela Sistema), os minutos viram valor em reais.

## Privacidade e segurança

### O que é mascarado antes de gravar

O texto que o bot envia (logs, `note` do `ORCH_DONE`, valores de `ORCH_STATE_SET`) passa por `internal/redact` antes de ser guardado ou enviado à tela:

- senhas, tokens, cookies, chaves de API e segredos (`senha=...`, `token: ...`, `Bearer ...`, `Authorization: Basic ...`);
- JWT, chaves AWS, chaves GitHub e chaves `sk-`;
- e-mail, CPF, CNPJ, telefone e número de cartão;
- valores em reais com formato de moeda (`R$ 1.234,56`, `1.234,56`);
- sequências de 8 dígitos ou mais.

Valores sob chaves sensíveis (senha, token, secret, chave, api key, cpf, cnpj, cartão, credencial, cookie) viram `"[segredo]"`.

### O que NÃO é mascarado

A detecção é por padrão (regex), então **não** cobre:

- nomes de pessoas;
- endereços e CEP;
- RG;
- valores sem formato de moeda (ex.: `1500`).

A defesa principal é o bot não imprimir esses dados. O `bot.json`, o `.env` e os arquivos de credencial ficam no bot e não entram no protocolo.

### Retenção

| Dado | Prazo |
|------|-------|
| Detalhes (logs e execuções) | 24 h (`retencao_detalhes_horas`) |
| Resumos agregados (estatísticas diárias) | 7 dias (`retencao_resumo_dias`) |
| Arquivos esquecidos na inbox | 7 dias (`retencao_inbox_dias`) |
| Arquivos de outbox, done e error | 24 h (mesmo prazo dos detalhes) |
| Log do próprio orquestrador (`logs/orchestrator.log`) | 24 h, com rotação a cada 12 h ou 5 MB |
| Estado dos bots (`ORCH_STATE_SET`) | 24 h após a última escrita da chave |

A limpeza roda ao iniciar e a cada 15 minutos.

### Segurança da API local

- Escuta só em `127.0.0.1`.
- **Token de sessão:** 32 bytes aleatórios, gravados em `data/session.token` (permissão 0600) e apagados ao encerrar.
  `GET /login?t=<token>` troca o token por um cookie `orch_session` (`HttpOnly; SameSite=Strict`) com um id aleatório
  **separado** do token, guardado só em memória. O token nunca vai para o cookie e nunca é aceito na query de `/api/*`.
- **Bearer:** `Authorization: Bearer <token>` vale para scripts, como o `encerrar.bat`.
- **CSRF:** métodos que alteram dados exigem `X-Orch: 1`; se houver `Origin`, precisa ser o próprio servidor.
- **DNS rebinding:** `Host` precisa ser `127.0.0.1:<porta>` ou `localhost:<porta>`.
- **CSP:** `default-src 'self'`, `script-src 'self'`, `frame-ancestors 'none'`, `form-action 'none'`, entre outras.
- **Job Object (Windows):** cada bot é criado suspenso, preso a um Job Object e só então retomado; se o orquestrador cair,
  os bots morrem junto. Se o job falhar, o bot roda mesmo assim e um aviso é registrado.
- Nenhuma rota devolve conteúdo de arquivo de bot nem caminhos absolutos fora do necessário.

Detalhes do contrato e dos códigos de erro estão em [src/docs/API.md](src/docs/API.md). As decisões estão em [docs/adr](docs/adr/README.md).

## Arquitetura

Pacotes Go e dependências internas:

```mermaid
flowchart LR
    main["cmd/orchestrator<br/>(main, janela, sessão)"]
    web["internal/web<br/>(API, SSE, UI embutida)"]
    runner["internal/runner<br/>(processos, protocolo)"]
    chains["internal/chains<br/>(cadeias)"]
    store["internal/store<br/>(estado, logs, retenção)"]
    redact["internal/redact<br/>(máscara)"]
    bots["internal/bots<br/>(descoberta)"]
    handoff["internal/handoff<br/>(pastas de troca)"]
    config["internal/config<br/>(configuração)"]

    main --> web
    main --> runner
    main --> chains
    main --> store
    main --> bots
    main --> handoff
    main --> config
    main --> redact
    web --> runner
    web --> chains
    web --> store
    web --> bots
    web --> handoff
    runner --> store
    runner --> bots
    runner --> handoff
    chains --> runner
    chains --> store
    store --> redact
    store --> config
    bots --> config
    runner --> config
```

Fluxo de uma execução, do bot até a tela:

```mermaid
sequenceDiagram
    participant Bot as Bot (AutoHotkey)
    participant Runner as runner
    participant Store as store
    participant Hub as web.Hub (SSE)
    participant UI as Interface (navegador)

    UI->>Runner: POST /api/bots/{id}/start
    Runner->>Bot: cria processo (suspenso, Job Object, depois retomado)
    loop stdout do bot
        Bot->>Runner: linha ORCH_* ou texto
        Runner->>Runner: interpreta o protocolo
        Runner->>Store: grava (texto passa por redact)
        Store->>Hub: evento log / progress / execution / alert
    end
    Hub-->>UI: data: {type, data} via /api/events
    UI->>UI: atualiza painel, logs e histórico
```

Os tipos de evento SSE são `log`, `execution`, `progress`, `alert` e `chain`. O `runner` publica pela interface
`Publisher`, implementada pelo `web.Hub`.

## Estrutura de pastas

```text
orchestrator-V2/
├── orchestrator.exe        executável gerado pelo build
├── start.bat               inicia o orquestrador
├── encerrar.bat            encerra pela API (ou força com taskkill)
├── bots/                   bots (uma pasta por bot com bot.json)
│   ├── _sdk/               SDK AutoHotkey (orchestrator_sdk.ahk)
│   └── _exemplos/          bot de exemplo
├── config/
│   ├── orchestrator.json   configuração (porta, retenções, caminhos do AutoHotkey)
│   └── chains.json         cadeias de bots
├── data/                   estado em JSON, session.token e session.port (ignorados pelo git)
├── handoff/                pastas inbox/outbox/done/error de cada bot
├── logs/                   orchestrator.log e logs por hora (ignorados pelo git)
├── tools/ahk/              AutoHotkey portátil, se houver
├── src/                    código-fonte em Go
│   ├── build.sh            build a partir do Linux/WSL
│   ├── build.bat           build no Windows
│   ├── go.mod              módulo "orchestrator", Go 1.23
│   ├── cmd/orchestrator/   ponto de entrada, janela do Edge, sessão, logs
│   ├── internal/           bots, chains, config, handoff, redact, runner, store, web
│   └── docs/API.md         contrato da API e protocolo dos bots
├── docs/adr/               registros de decisões de arquitetura
└── _legado_python/         versão anterior (Python + React), para referência
```

## Configuração

`config/orchestrator.json` (todo campo ausente usa o padrão; arquivo inválido gera um aviso na tela Sistema):

| Chave | Padrão | Significado |
|-------|--------|-------------|
| `porta` | 8471 | porta do servidor local |
| `descoberta_intervalo_segundos` | 30 | intervalo para procurar bots novos (mínimo 5) |
| `timeout_padrao_segundos` | 3600 | tempo limite padrão (0 = sem limite) |
| `tolerancia_heartbeat_segundos` | 180 | sem heartbeat por esse tempo (depois do primeiro), gera um alerta "sem sinal de vida"; o bot não é encerrado por isso |
| `espera_apos_done_segundos` | 3 | com `close_on_done: true`, espera esse tempo após `ORCH_DONE` antes de encerrar o bot |
| `minutos_poupados_padrao` | 0 | valor padrão de minutos por execução |
| `valor_hora_reais` | 0 | custo da hora de trabalho, para converter minutos em reais |
| `retencao_detalhes_horas` | 24 | retenção de logs e execuções |
| `retencao_inbox_dias` | 7 | retenção de arquivos esquecidos na inbox |
| `retencao_resumo_dias` | 7 | retenção dos resumos diários |
| `ahk_caminhos` | caminhos padrão do AutoHotkey v2 | onde procurar o AutoHotkey |

O AutoHotkey é procurado em `tools\ahk` (AutoHotkey64/AutoHotkey/AutoHotkey32.exe), nos caminhos de `ahk_caminhos`,
em `tools\ahk\AutoHotkeyUX.exe` e no PATH.

## Como compilar e testar

Pré-requisito: **Go 1.23** (o `go.mod` declara `go 1.23`). Não é preciso Python, Node nem compilador C (`CGO_ENABLED=0`).

Gerar o executável:

```bash
# Linux / WSL
cd src && ./build.sh          # gera ../orchestrator.exe (VERSION=2.0.0 por padrão)
```

```bat
rem Windows
cd src
build.bat
```

Ambos usam `GOOS=windows GOARCH=amd64 CGO_ENABLED=0`, `-trimpath` e `-ldflags "-s -w -H windowsgui -X main.version=..."`
(sem janela de console).

Testes e checagens:

```bash
cd src
go test ./...                          # testes unitários e de integração
go test -cover ./...                   # cobertura por pacote
GOOS=windows GOARCH=amd64 go vet ./... # análise estática do código de Windows, feita a partir do Linux
```

### Qualidade (medido)

Rodado com Go 1.23.4, sem cache (`go test -count=1`):

- **152 casos de teste** (contados no `go test -v`, incluindo subtestes), todos passando, em **9 pacotes**; nenhuma falha.
- Cobertura por pacote (declarações):

| Pacote | Cobertura |
|--------|-----------|
| `cmd/orchestrator` | 31,7% (grande parte é código específico do Windows, que não roda no teste) |
| `internal/bots` | 72,8% |
| `internal/chains` | 85,9% |
| `internal/config` | 52,5% |
| `internal/handoff` | 83,7% |
| `internal/redact` | 71,4% |
| `internal/runner` | 80,0% |
| `internal/store` | 83,6% |
| `internal/web` | 75,7% |
| **Total** | **74,5%** |

- `GOOS=windows go vet ./...` sem avisos.
- Os testes cobrem, entre outros: máscara de dados (tabela de casos, incluindo falsos positivos evitados), protocolo
  `ORCH_*` e limites, escrita atômica e nomes perigosos na handoff, retenção, cadeias, autenticação, cabeçalhos
  de segurança e limites de tamanho na API.

## Limitações conhecidas

- **Partes específicas do Windows** (Job Object com criação suspensa, `taskkill`, `msedge --app`, `MessageBoxW`, `encerrar.bat`)
  foram validadas por compilação cruzada (`GOOS=windows go vet`) e por revisão, mas **ainda precisam de um teste manual no Windows**.
- **O SDK AutoHotkey não foi executado** num AutoHotkey real. Os exemplos seguem a documentação do AutoHotkey v2, mas o
  primeiro uso real pode revelar ajustes.
- **Não há `-race`:** os testes não foram rodados com o detector de corrida do Go, que exige cgo.
- **O `.exe` não é assinado.** O SmartScreen pode alertar na primeira execução.
- A máscara é por padrão (regex). Nomes e endereços não são detectados (ver [Privacidade](#o-que-não-é-mascarado)).
- Os dados ficam em arquivos JSON, sem consultas complexas nem backup automático (ADR 0002).

## Migração a partir do legado

A versão anterior está em `_legado_python/` (backend Python com FastAPI, frontend React com Vite e banco SQLite em
`data/orchestrator.db`). Ela não é usada pelo novo executável e foi mantida só para referência.

O que mudou para quem usa:

- Não é mais preciso instalar Python nem Node. Basta o `orchestrator.exe` e o `start.bat`.
- A configuração está em `config/orchestrator.json` (antes `config/settings.json`), com chaves em português e novos nomes de retenção.
- O banco SQLite do legado não é lido pelo novo sistema; o histórico começa do zero.
- Bots que já existiam aparecem sozinhos (sem `bot.json`) e já rodam; para ganho medido, configure os minutos por item na tela Bots → Ganho e chame `OrchItems()` do SDK no script.
- O relatório de telemetria antigo foi movido para `_legado_python/docs/RELATORIO_TELEMETRIA.md`.
- Mudanças de versão estão em [CHANGELOG.md](CHANGELOG.md).
