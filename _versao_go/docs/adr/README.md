# Registros de decisões de arquitetura (ADR)

Cada ADR registra uma decisão estrutural: contexto, decisão, alternativas e consequências.
Decisões aceitas ficam em vigor; uma decisão substituída recebe o status "superseded" e aponta para a nova.

| ADR | Título | Status | Data |
|-----|--------|--------|------|
| [0001](0001-go-em-exe-unico.md) | Go num único .exe, em vez de Python, Node, PowerShell ou Electron | aceita | 2026-12-18 |
| [0002](0002-json-com-retencao-em-vez-de-sqlite.md) | Armazenamento em JSON/JSONL com retenção, em vez de SQLite | aceita | 2026-12-18 |
| [0003](0003-privacidade-por-padrao.md) | Privacidade por padrão (mascaramento antes de gravar e retenção curta) | aceita | 2026-12-18 |
| [0004](0004-seguranca-da-api-local.md) | Segurança da API local (Host, X-Orch/Origin, token de sessão, cookie com ID separado) | aceita | 2026-12-18 |
| [0005](0005-janela-edge-app.md) | Janela via Edge `--app`, em vez de WebView2 embutido | aceita | 2026-12-18 |
| [0006](0006-handoff-com-escrita-atomica.md) | Troca de arquivos entre bots via handoff/ com escrita atômica | aceita | 2026-12-18 |

Para o contrato da API, veja [src/docs/API.md](../../src/docs/API.md). Para uma visão geral, veja o [README](../../README.md).
