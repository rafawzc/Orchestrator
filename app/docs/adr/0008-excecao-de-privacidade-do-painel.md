# ADR 0008: Exceção de privacidade para o painel ao vivo (dado real só em memória)

- **Status:** aceita (aprovada pelo usuário)
- **Data:** 2026-12-18
- **Altera:** [ADR 0003](../../../_versao_go/docs/adr/0003-privacidade-por-padrao.md) — "mascarar antes de gravar ou enviar à UI"
- **Contrato:** [BOT-PANEL.md](../BOT-PANEL.md), seção 9

## Contexto

Pela ADR 0003, todo texto vindo do bot é mascarado antes de ir para o disco ou para a UI. O painel ao vivo
(ADR 0007) só serve se mostrar o dado de verdade: nome, e-mail, telefone, ficha e valores na planilha, a prévia
da mensagem com o nome do cliente e o resultado do Planetun e do PIX para copiar e colar em outro sistema.
Com máscara, o operador não consegue conferir nem usar o resultado. Os segredos dos bots (senha do COB, login
do Planetun) também passam a ser digitados no orquestrador.

## Decisão

Separar o que vem do bot em classes:

1. **Registro (como hoje):** `ORCH_LOG`, texto solto, `ORCH_STATE_SET`, nota do `ORCH_DONE`, execuções, alertas e
   log técnico continuam mascarados e retidos por 24 h.
2. **Painel ao vivo (exceção):** `ORCH_UI`, `ORCH_RESULT`, `ORCH_PROMPT`, `data`/`error` do ACK, argumentos de
   comandos, prévia e texto copiado vão **sem máscara**, mas **só em memória** (`PanelStore` por execução e
   na página), com limites (8 MB por painel, 32 MB no total) e descarte ao fechar a aba, ao reiniciar o
   orquestrador ou com 24 h. Nunca vão para Store, `applog`, nota de execução, alertas ou evento `logs`.
   Linha inválida desses tipos é descartada sem registrar o conteúdo.
3. **Segredo:** campos `secret` ficam no Windows Credential Manager (DPAPI se a API falhar), saem só para o stdin
   do bot e nunca voltam para a UI (que recebe `has_value`).
4. **Copiar** passa pelo host (`POST /api/clipboard` → `A_Clipboard`) e nunca é registrado.

## Alternativas consideradas

### Alternativa 1: Manter a máscara também no painel
- **Prós:** nenhuma exceção à regra.
- **Contras:** o painel perde a função: não dá para conferir a planilha nem copiar o resultado.
- **Por que não:** inviabiliza o pedido do usuário.

### Alternativa 2: Mostrar sem máscara e gravar no histórico
- **Prós:** daria para rever lotes antigos.
- **Contras:** dado pessoal em disco e no log; volta ao problema que a ADR 0003 resolveu.
- **Por que não:** o ganho não paga o risco; o operador copia o que precisa na hora.

### Alternativa 3: Revelar dado por clique ("mostrar") com máscara por padrão
- **Prós:** reduz exposição em tela.
- **Contras:** atrapalha a operação contínua (planilha inteira) e a cópia em massa; mais código na UI.
- **Por que não:** a tela é do próprio operador, que já vê esses dados nos sistemas de origem.

## Consequências

### Positivas
- O painel mostra e copia o dado real, como as janelas dos bots faziam.
- Disco, logs e histórico continuam com a garantia da ADR 0003.
- Segredos saem dos arquivos/cofres de cada bot e ficam num lugar só, protegido pelo Windows.

### Negativas
- Há dois caminhos de dado com regras diferentes; quem mexer no parser precisa saber qual é qual
  (documentado em BOT-PANEL.md e coberto por teste).
- Dado real fica na memória do processo do orquestrador e do WebView2 enquanto a aba estiver aberta.
- Texto copiado sai do controle do orquestrador (vai para onde o operador colar).

### Riscos
- **Vazamento por log de erro** (ex.: mensagem de exceção com trecho do JSON) → mensagens do código do painel
  citam só tipo, tamanho e id; teste que injeta dado falso e confere que não aparece em Store/applog.
- **Fallback do parser gravando a linha** → os prefixos novos nunca caem no "linha vira log"; teste dedicado.
- **Captura de tela/demonstração do portfólio** com dado real → usar o bot de exemplo com dados inventados.
- **Segredo no stdin** fica legível por quem depura o processo do bot → aceitável (mesmo usuário Windows); nunca
  em linha de comando nem em variável de ambiente.
