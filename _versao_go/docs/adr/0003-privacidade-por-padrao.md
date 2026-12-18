# ADR 0003: Privacidade por padrão (mascaramento antes de gravar e retenção curta)

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

Os bots lidam com dados de pessoas (e-mails, CPF, telefones, chaves PIX, valores de clientes). Os logs
do orquestrador e o histórico das execuções são exibidos na interface e poderiam ser copiados para
fora. Um vazamento aqui é um incidente, e o software é um portfólio que será mostrado publicamente.
Confiar só na disciplina de quem escreve o bot não basta.

## Decisão

1. **Mascarar antes de gravar.** Todo texto vindo do bot (linhas de log, `note` de `ORCH_DONE`, valores de
   `ORCH_STATE_SET`) passa por `internal/redact` antes de entrar no store ou no SSE. Padrões detectados por regra:
   segredos (senha, token, chave, cookie etc.), e-mail, CPF/CNPJ, telefone, cartão, valores em reais com formato
   de moeda, JWT, Bearer/Basic, chaves AWS, GitHub e `sk-`. O valor sob chave sensível vira `"[segredo]"`.
2. **Reter pouco.** Detalhes (logs e execuções) por 24 h (`retencao_detalhes_horas`); resumos agregados por
   7 dias (`retencao_resumo_dias`); arquivos esquecidos na inbox por 7 dias (`retencao_inbox_dias`); log do próprio
   orquestrador por 24 h.
3. **Declarar o limite.** A detecção por regra não cobre nomes de pessoas, endereços, CEP, RG nem valores sem
   formato de moeda. Isso está escrito na documentação e no SDK: o bot não deve imprimi-los.

## Alternativas consideradas

### Alternativa 1: Não mascarar e confiar no bot
- **Prós:** nada a manter.
- **Contras:** um único `print` errado vaza dado; a responsabilidade fica distribuída.
- **Por que não:** não é seguro por padrão.

### Alternativa 2: Criptografar o store em repouso
- **Prós:** protege contra leitura do disco.
- **Contras:** exige gerenciamento de chave; não protege contra a interface mostrando o dado; complexidade alta
  para um executável sem dependências.
- **Por que não:** o risco principal é o dado chegar à tela e aos logs, não o disco. A retenção curta reduz
  a janela de exposição de qualquer forma.

### Alternativa 3: Mascarar só na tela
- **Prós:** simples de implementar.
- **Contras:** o dado continua no disco e no log.
- **Por que não:** a máscara precisa valer para tudo que é gravado.

## Consequências

### Positivas
- Dados pessoais detectados por padrão não ficam gravados nem aparecem na interface.
- Retenção curta limita o que pode vazar de um disco ou de uma cópia.
- Testes de tabela em `internal/redact` documentam o comportamento e os falsos positivos evitados
  (ex.: "Basic configuration" não é mascarado).

### Negativas
- Regex não pega tudo: nomes e endereços continuam passando. A defesa principal é o bot não imprimi-los.
- Falsos positivos são possíveis (um número longo de 8+ dígitos vira `[numero]`).
- Com retenção de 24 h, o histórico de detalhes some; a comparação de longo prazo usa só os resumos de 7 dias.
