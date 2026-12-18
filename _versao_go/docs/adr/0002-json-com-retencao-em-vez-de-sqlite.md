# ADR 0002: Armazenamento em JSON e JSONL com retenção, em vez de SQLite

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

O orquestrador guarda execuções, alertas, estatísticas diárias, runs de cadeias, estado dos bots e logs.
A volumetria é pequena (um operador, dezenas de bots, poucos dias de detalhe) e a retenção é curta
por privacidade (ADR 0003): detalhes ficam 24 h e resumos 7 dias. O legado usava SQLite
(`data/orchestrator.db`). O executável precisa continuar sem dependências, e a janela de escrita precisa
ser segura mesmo se o processo cair no meio.

## Decisão

Persistir em arquivos na pasta `data/`:
- `executions.json`, `alerts.json`, `stats.json`, `chain_runs.json`, `bot_state.json`, `meta.json`: estado
  completo, regravado com **escrita atômica** (`config.WriteFileAtomic`: arquivo temporário, `Sync`, `Rename`).
- `logs/AAAAMMDD-HH.jsonl`: logs por hora, em anexo.
- Ao abrir, arquivo corrompido é renomeado (não apagado) e o store segue com o que conseguir ler.
- A limpeza (`Store.Prune`) roda ao iniciar e a cada 15 minutos.

## Alternativas consideradas

### Alternativa 1: SQLite
- **Prós:** consultas SQL, transações, índices, já usado no legado.
- **Contras:** exige driver CGO (`mattn/go-sqlite3`) ou um driver Go puro de terceiros; quebra o `CGO_ENABLED=0`
  e a regra de só biblioteca padrão; mais um arquivo para proteger e apagar com retenção.
- **Por que não:** a volumetria não justifica, e o build ficaria mais frágil.

### Alternativa 2: Apenas JSONL (um arquivo append-only)
- **Prós:** simples, sem reescrita.
- **Contras:** estados como "última execução" e estatísticas exigem reler tudo; apagar por retenção fica caro.
- **Por que não:** usamos JSONL só para logs, onde o padrão append-only encaixa.

### Alternativa 3: Memória sem persistência
- **Prós:** nada a apagar.
- **Contras:** o operador perde o histórico e a comparação com dias anteriores ao reiniciar.
- **Por que não:** o objetivo do painel inclui comparar com resultados recentes.

## Consequências

### Positivas
- Zero dependências e build puro em Go.
- Arquivos legíveis à mão e fáceis de apagar, o que combina com a retenção curta.
- Escrita atômica evita arquivo pela metade mesmo com queda de energia durante a gravação.

### Negativas
- Sem consultas complexas: a lógica de filtro (`/api/logs?bot=&level=&q=`) roda em memória.
- Os dados do store ficam em memória enquanto o processo roda; o limite de volume é controlado por constantes
  (ex.: 20.000 linhas de texto por execução) e não por índices.
- `persist_error` em `/api/system` mostra falhas de gravação, mas não há replicação nem backup automático.
