# Registros de decisões de arquitetura (ADR) — versão AutoHotkey

Cada ADR registra uma decisão estrutural: contexto, decisão, alternativas e consequências.
Decisões aceitas ficam em vigor; uma decisão substituída recebe o status "superseded" e aponta para a nova.

A numeração continua a da versão Go para que "ADR 0003" signifique sempre a mesma coisa. As ADRs 0001 a 0006
estão em [`_versao_go/docs/adr/`](../../../_versao_go/docs/adr/README.md); as regras de privacidade (0003) e de
handoff (0006) continuam valendo aqui.

| ADR | Título | Status | Data |
|-----|--------|--------|------|
| [0007](0007-canal-bidirecional-e-painel.md) | Canal bidirecional por stdin e painel de bot desenhado por esquema | aceita | 2026-12-18 |
| [0008](0008-excecao-de-privacidade-do-painel.md) | Exceção de privacidade para o painel ao vivo (dado real só em memória) | aceita | 2026-12-18 |

Para o contrato da ponte, veja [BRIDGE.md](../BRIDGE.md); para o painel de bots, [BOT-PANEL.md](../BOT-PANEL.md).
