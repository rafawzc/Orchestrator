# Changelog

Formato baseado em [Keep a Changelog](https://keepachangelog.com/pt-BR/1.1.0/).

## [2.0.0] - 2026-12-18

Reescrita completa. O orquestrador deixou de ser Python (FastAPI) + React (Vite) e passou a ser um único
`orchestrator.exe` em Go, só com a biblioteca padrão, com a interface web embutida. Ver
`_legado_python/` para a versão anterior e [docs/adr](docs/adr/README.md) para as decisões.

### Adicionado
- Executável único, sem instalação: não exige Python, Node nem runtime. A interface abre numa janela do Edge (`--app`).
- Descoberta automática de bots em `bots/` (pastas com `bot.json`; pastas começando com `_` são ignoradas).
- Protocolo de saída dos bots (`ORCH_LOG`, `ORCH_HEARTBEAT`, `ORCH_ITEMS`, `ORCH_ITEMS_FAILED`, `ORCH_DONE`, `ORCH_STATE_SET`)
  e SDK em AutoHotkey v2 (`bots/_sdk/orchestrator_sdk.ahk`).
- Ganho de tempo medido (itens x minutos por item) e estimado (minutos por execução com sucesso), com a visão de semana e de dia.
- Cadeias de bots (`config/chains.json`) e troca de arquivos entre bots pela pasta `handoff/` com escrita atômica.
- Interface com tempo real via SSE: painel, bots, logs, histórico, cadeias, pastas, alertas e sistema.
- Segurança da API local: escuta só em `127.0.0.1`, validação de `Host`, `X-Orch`/`Origin`, token de sessão com cookie de
  id separado, CSP e cabeçalhos de segurança.
- Privacidade por padrão: mascaramento de dados pessoais antes de gravar (`internal/redact`) e retenção curta
  (detalhes 24 h, resumos e inbox 7 dias, log do orquestrador 24 h).
- `start.bat`, `encerrar.bat` e scripts de build (`src/build.sh`, `src/build.bat`).
- Testes automatizados (`go test ./...`, 152 casos em 9 pacotes, todos passando).

### Alterado
- Armazenamento passou de SQLite para arquivos JSON/JSONL com escrita atômica e retenção (ADR 0002).
- Configuração em `config/orchestrator.json` com nomes em português.

### Removido
- Backend Python/FastAPI e frontend React/Vite (movidos para `_legado_python/`, sem apagar nada).
- Dependência de Python e Node para execução e build.

### Limitações conhecidas
- Partes específicas do Windows (Job Object com criação suspensa, `taskkill`, `msedge --app`, `MessageBoxW`,
  `encerrar.bat`) foram validadas por compilação cruzada (`GOOS=windows go vet`) e por revisão, mas ainda precisam de teste manual no Windows.
- O SDK AutoHotkey não foi executado num AutoHotkey real.
- Os testes não rodam com `-race`.
- O executável não é assinado; o SmartScreen pode alertar na primeira execução.
