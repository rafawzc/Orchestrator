# ADR 0006: Troca de arquivos entre bots via handoff/ com escrita atômica

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

Bots encadeados trocam arquivos: um bot gera um resumo ou planilha que outro vai processar. Um bot
pode ler um arquivo enquanto outro ainda está escrevendo, e um nome repetido não pode sobrescrever
um resultado anterior. Além disso, arquivos com nomes perigosos (caminhos, nomes reservados do Windows)
não podem entrar nas pastas.

## Decisão

Cada bot recebe `handoff/<bot>/` com `inbox/`, `outbox/`, `done/` e `error/`.
- **Escrita atômica:** o conteúdo vai para `.parcial-*` na mesma pasta e só então é renomeado
  (`WriteAtomic`, `OrchWriteOutput` no SDK). Quem lê nunca vê arquivo pela metade.
- **Nunca sobrescrever:** `moveNoClobber` usa `os.Link` (ou confere com `Lstat`) e, se o nome existir,
  o SDK acrescenta `_1`, `_2`.
- **Nomes validados:** `SafeName` aceita letras, números, espaço, `._()-`, até 120 caracteres; recusa nomes
  reservados do Windows (CON, NUL, COM1 etc.).
- **Listagem sem conteúdo:** a API lista só nome, tamanho e data (até 50 por pasta).
- **Limpeza:** `handoff.Prune` apaga `outbox`/`done`/`error` após 24 h e `inbox` após 7 dias; `.parcial-*` órfãos após 1 h.

## Alternativas consideradas

### Alternativa 1: Banco de dados como fila
- **Prós:** transações e controle de estado.
- **Contras:** dependência extra (ADR 0002); os bots são scripts AHK que leem arquivos mais facilmente que consultas.
- **Por que não:** o contrato é de arquivos, que qualquer script consegue usar.

### Alternativa 2: Bots chamam uns aos outros via HTTP
- **Prós:** comunicação explícita.
- **Contras:** acopla os bots à API; exige que o bot esteja de pé.
- **Por que não:** a troca por pasta funciona sem API e sobrevive a reinícios.

### Alternativa 3: Pasta compartilhada sem regras
- **Prós:** nada a implementar.
- **Contras:** leitura de arquivo parcial, sobrescrita e nomes perigosos.
- **Por que não:** os três problemas acontecem na prática com bots que escrevem devagar.

## Consequências

### Positivas
- O consumidor sempre vê arquivos completos.
- Reprocessar é mover de `error/` para `inbox/` pela API (`POST /api/handoff/{bot}/move`).
- Testes em `internal/handoff` cobrem nomes perigosos, sobrescrita e limpeza.

### Negativas
- Sem transação: um arquivo pode ser movido para `done/` antes de o resultado estar na `outbox/`, se o bot
  não seguir a ordem certa. Isso é responsabilidade do bot (o SDK ajuda).
- O limite de 20 MB por upload e de 50 arquivos listados por pasta são valores fixos.
- Em Windows, `os.Link` pode não ser suportado por algum sistema de arquivos; o código cai para `Lstat` + `Rename`, com uma janela de corrida pequena.
