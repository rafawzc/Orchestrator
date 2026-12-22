# Orchestrator

[![CI](https://github.com/rafawzc/Orchestrator/actions/workflows/ci.yml/badge.svg)](https://github.com/rafawzc/Orchestrator/actions/workflows/ci.yml)

Aplicativo de Windows para rodar, acompanhar e medir bots de automação num só lugar.
O motor é em **AutoHotkey v2** e a interface em **HTML, CSS e JavaScript puro**, dentro de uma janela **WebView2**.
Não tem servidor, não precisa de administrador e abre com duplo clique.

![Painel com o tempo poupado pelos bots](docs/imagens/painel.png)

> As imagens são do modo de demonstração. Bots, nomes e números são inventados.

## Sumário

- [O problema](#o-problema)
- [O que ele faz](#o-que-ele-faz)
- [Os bots](#os-bots): [E-mail de Boletos](#bot-e-mail-de-boletos) · [PIX](#bot-pix) · [Planetun](#robô-planetun) · [WhatsBot](#whatsbot)
- [Como funciona por dentro](#como-funciona-por-dentro)
- [Privacidade e segurança](#privacidade-e-segurança)
- [Como experimentar](#como-experimentar)
- [Como criar um bot](#como-criar-um-bot)
- [Testes](#testes)
- [Decisões técnicas](#decisões-técnicas)
- [Estrutura do repositório](#estrutura-do-repositório)

## O problema

Cada bot era um script solto, com a própria janela, atalhos e senhas em arquivo. Não havia como saber se rodou,
quantos itens processou, por que falhou ou quanto tempo de trabalho economizou. E, como os bots lidam com dados de
clientes, um log descuidado podia virar vazamento.

O ambiente também impunha limites: computadores corporativos que bloqueiam executáveis desconhecidos, sem Python e
com usuários que não usam terminal.

## O que ele faz

- **Reúne os bots.** Cada bot roda numa aba, com botões, progresso, tabela ao vivo, log e resultados para copiar.
- **Mede o ganho.** Separa o tempo *medido* (itens processados × minutos por item) do *estimado* (minutos fixos por execução com sucesso).
- **Protege os dados.** Mascara dados pessoais antes de gravar e guarda as senhas no cofre do Windows.
- **Descobre bots sozinho.** Basta criar uma pasta com um `bot.json`; ela aparece em até 30 segundos.
- **Se atualiza.** Ao abrir, procura uma versão nova, confere a integridade do pacote e desfaz a troca se algo falhar.

| Tela | Para que serve |
|---|---|
| Painel | Tempo e valor poupados, comparados com a média dos dias anteriores |
| Bots | Iniciar, parar, configurar e abrir a aba de cada bot |
| Logs | Registro ao vivo, com filtros |
| Histórico | Execuções recentes, com resultado, itens e duração |
| Cadeias | Sequências de bots sem painel, um depois do outro |
| Pastas | Arquivos de entrada, saída, concluídos e com erro |
| Alertas | Falhas e avisos |
| Sistema | Versões, tempo ligado e custo por hora usado no cálculo do ganho |

![Lista de bots](docs/imagens/bots.png)

## Os bots

São quatro bots, criados para rotinas reais de um setor de cobrança.

> **O código deles não está neste repositório.** Eles contêm endereços internos e regras de negócio. Aqui ficam a
> documentação, os [esboços dos painéis](app/docs/BOT-PANEL.md#11-esboços-de-botjson-por-bot), o SDK e dois bots de exemplo.

| Bot | Entrada | O que entrega | Ganho calculado por |
|---|---|---|---|
| [E-mail de Boletos](#bot-e-mail-de-boletos) | Fichas em CSV ou texto colado | E-mail pronto ou enviado, com boleto e Pix | 3 min por item |
| [PIX](#bot-pix) | Contratos em CSV ou texto colado, e uma data | Lista de quem pagou e por qual meio | 25 min por execução |
| [Planetun](#robô-planetun) | Contratos em CSV ou TXT | Contratos com e sem resultado na consulta | 2 min por item |
| [WhatsBot](#whatsbot) | Contatos em CSV ou texto colado | Mensagens enviadas e situação de cada contato | 1 min por item |

Os minutos são os valores padrão de cada bot e podem ser ajustados na tela Bots.

**O que todos têm em comum**

- Controlam um Chrome separado, com perfil próprio, pelo Chrome DevTools Protocol (CDP). Não dependem da posição do mouse nem de imagens da tela.
- Aceitam planilhas com layouts diferentes: detectam separador, codificação e colunas.
- Podem ser pausados, retomados e interrompidos em pontos seguros.
- Mostram os dados reais só na tela. No registro ficam contagens e textos mascarados.
- Trazem o manual de uso na própria aba, no botão **Como usar**.

### Bot E-mail de Boletos

Prepara o e-mail de cobrança de cada cliente, com o boleto e o QR Code Pix em anexo.

```mermaid
flowchart LR
    A[Fichas] --> B[Localiza o cliente<br/>e o acordo em aberto]
    B --> C[Baixa boleto e QR Code<br/>e copia a chave Pix]
    C --> D[Confere os arquivos]
    D --> E[Monta o e-mail<br/>no Outlook Web]
    E --> F{Modo}
    F -->|padrão| G[Rascunho]
    F -->|opcional| H[Envio]
```

1. O operador carrega a planilha ou cola as fichas e, se quiser, ajusta o modelo da mensagem.
2. O bot busca cada ficha no sistema de cobrança e seleciona o acordo mais recente em aberto, de preferência do mês atual. Acordos pagos ficam de fora.
3. Baixa o boleto (PDF) e o QR Code (PNG) e captura a chave Pix.
4. Monta o e-mail com destinatário, cópia, assunto, mensagem, assinatura e anexos.
5. Valida tudo e deixa como rascunho ou envia.

**Cuidados para não enviar errado**

- Começa em modo rascunho. O envio automático exige confirmação.
- Um acordo já enviado nunca é reenviado.
- Confere se os anexos são do acordo certo e se não mudaram desde o download (hash SHA-256).
- Se o Outlook não confirmar um envio, o lote para e pede conferência manual. As demais falhas afetam só a ficha em questão.

A mensagem aceita modelos salvos e variáveis como `{{nome}}`, `{{acordo}}`, `{{vencimento}}` e `{{pix}}`.

### Bot PIX

Confere se os contratos de uma lista tiveram pagamento na data escolhida e identifica o meio usado.

```mermaid
flowchart LR
    A[Contratos + data] --> B[Ignora os que já<br/>estão pagos]
    B --> C[Consulta as parcelas<br/>no sistema web]
    C --> D[Compara data e valor]
    D --> E[PIX]
    D --> F[Site]
    D --> G[Sem pagamento]
```

1. O operador escolhe a data (nunca futura) e informa a planilha ou cola ficha, valor e contrato.
2. O bot consulta cada contrato e soma as baixas daquele dia, sem contar estornos.
3. Compara o valor encontrado com o da planilha: se bate, classifica como PIX; se é diferente, como pagamento pelo site.
4. O resultado sai pronto para colar na planilha, com todos juntos ou separados por situação.

**Detalhes que fazem diferença**

- Um erro na consulta aparece como *erro* na tabela e nunca entra na lista de pagos.
- Se a sessão do sistema cair, o bot entra de novo.
- Se o texto colado vier com linhas quebradas, ele remonta os registros e avisa. Dados inválidos são recusados, com o número das linhas.
- Ao parar no meio, o resultado parcial é entregue e a planilha continua disponível.

### Robô Planetun

Pesquisa uma lista de contratos no portal Planetun e separa os que têm registro de sinistro.

```mermaid
flowchart LR
    A[Planilha de contratos] --> B[Login e tela<br/>de listagem]
    B --> C[Pesquisa contrato<br/>por contrato]
    C --> D[Com resultado]
    C --> E[Sem resultado]
    C --> F[Tempo esgotado]
```

1. O operador abre o Chrome pelo painel. O bot tenta o login; se necessário, a pessoa entra manualmente.
2. Com a tela de listagem aberta, escolhe a planilha. O bot mostra quantos contratos achou e o tempo estimado antes de começar.
3. Cada contrato é pesquisado e a resposta é lida direto da página.
4. O resultado traz contrato, número, status, data, sinistro e telefone, pronto para copiar.

**Detalhes que fazem diferença**

- *Tempo esgotado* fica separado de *sem resultado*: uma página lenta não vira uma resposta errada.
- O botão **Diagnóstico da página** ajuda a descobrir o que mudou quando o portal não responde como esperado.

### WhatsBot

Envia uma mensagem para uma lista de contatos pelo WhatsApp Web, em ritmo controlado.

```mermaid
flowchart LR
    A[Contatos] --> B[Limpa e valida<br/>os números]
    B --> C[Varia o texto]
    C --> D[Envia e confere]
    D --> E[Pausa]
    E --> C
    D --> F[Resultado<br/>por contato]
```

1. O operador cola os números ou importa um CSV. O bot encontra a coluna de telefone sozinho.
2. Escreve a mensagem ou escolhe um modelo. `{Olá|Oi|Bom dia}` alterna o texto entre os contatos.
3. O bot envia com intervalos aleatórios e pausas a cada lote, e tenta de novo quando falha.
4. A tabela mostra a situação e o motivo da falha de cada contato.

**Detalhes que fazem diferença**

- O progresso é salvo a cada contato. Se o bot for interrompido, pergunta se deve continuar de onde parou.
- Guarda os envios por 7 dias para não mandar a mesma mensagem duas vezes.
- Um indicador de risco acompanha falhas e quedas nas entregas, e avisa quando é melhor pausar.

## Como funciona por dentro

```mermaid
flowchart LR
    UI["Interface<br/>HTML + JS (WebView2)"] <-->|mensagens JSON| CORE["Motor<br/>AutoHotkey v2"]
    CORE -->|"stdin: comandos"| BOT["Processo do bot<br/>+ SDK"]
    BOT -->|"stdout: ORCH_*"| CORE
    BOT <-->|CDP| CH["Chrome do bot"]
    CORE --> MEM[("Memória<br/>dados reais do painel")]
    CORE --> DISK[("Disco<br/>registros mascarados")]
    CORE --> VAULT[("Cofre do Windows<br/>senhas")]
```

- **Sem servidor.** A interface conversa com o motor por mensagens internas da janela. Nenhuma porta de rede é aberta pelo aplicativo.
- **Um processo por bot.** Se um bot travar, os outros continuam. Se o Orchestrator fechar, o Windows encerra todos (Job Objects).
- **Protocolo em texto.** O bot escreve linhas como `ORCH_ITEMS 5` na saída padrão e recebe comandos em JSON pela entrada padrão.
- **Painel sem código de tela.** O bot descreve botões, tabelas e configurações no `bot.json`, e a interface desenha a aba.

![Aba de um bot em execução](docs/imagens/aba-do-bot.png)

Contratos completos: [painel dos bots](app/docs/BOT-PANEL.md) · [ponte entre interface e motor](app/docs/BRIDGE.md) · [atualização](app/docs/ATUALIZACAO.md).

## Privacidade e segurança

| Dado | Onde fica | Por quanto tempo |
|---|---|---|
| Logs e execuções | Disco, mascarados | 24 horas |
| Totais por dia, sem dados pessoais | Disco | 7 dias |
| Dados reais do painel | Só na memória | Até fechar a aba ou o aplicativo, no máximo 24 horas |
| Senhas dos bots | Cofre do Windows | Até serem trocadas ou removidas |

- A máscara cobre e-mail, CPF, CNPJ, telefone, cartão, valores em reais, senhas e tokens.
- **Limite conhecido:** nomes e endereços não são reconhecidos por regra. Por isso, os bots não devem escrevê-los no log.
- Os prazos acima são do Orchestrator. Alguns bots guardam o mínimo próprio para retomar um lote ou evitar envio repetido.
- A janela só navega na própria interface, e senhas salvas nunca voltam para a tela.
- O `.gitignore` bloqueia bots reais, credenciais, planilhas e logs.

## Como experimentar

### Só a interface, em qualquer sistema

O modo de demonstração roda no navegador, com dados inventados:

```bash
git clone https://github.com/rafawzc/Orchestrator.git
cd Orchestrator/app/web
python3 -m http.server 8000
```

Abra `http://localhost:8000/?mock=1`.

### O aplicativo, no Windows

1. Instale o [AutoHotkey v2](https://www.autohotkey.com/) só para o usuário atual. O WebView2 Runtime também é necessário; o Windows 11 já traz.
2. Copie `bots/_exemplos/exemplo_painel` para `bots/exemplo_painel`.
3. No `bot.ahk` copiado, troque `..\..\_sdk` por `..\_sdk` na linha do `#Include`.
4. Dê duplo clique em **Abrir Orchestrator.vbs**.

## Como criar um bot

Crie uma pasta em `bots/` com dois arquivos.

`bot.json`:

```json
{
  "id": "meu_bot",
  "name": "Meu bot",
  "entry": "bot.ahk",
  "type": "ahk",
  "minutes_per_item": 2,
  "close_on_done": true
}
```

`bot.ahk`:

```autohotkey
#Requires AutoHotkey v2.0
#Include "..\_sdk\orchestrator_sdk.ahk"

for caminho in OrchInputFiles("*.txt") {
    try {
        ; ... processa o arquivo ...
        OrchMarkDone(caminho)
        OrchItems(1)            ; conta para o ganho medido
    } catch {
        OrchMarkError(caminho)
        OrchItemsFailed(1)
    }
}
OrchDone(true, "Concluído")
```

Para ter uma aba com botões, tabela e configurações, veja o [`exemplo_painel`](bots/_exemplos/exemplo_painel).
O guia completo está em [`bots/LEIA-ME.txt`](bots/LEIA-ME.txt).

## Testes

São 167 casos no motor e 52 na lógica da interface.

```bash
# motor (Windows)
AutoHotkey64.exe /ErrorStdOut app\tests\run_tests.ahk

# interface (Node 22 ou mais novo)
node --test app/tests/web/*.test.mjs
```

A cada pull request, o GitHub Actions roda os testes do motor no Windows e confere a sintaxe do JavaScript.
O merge na `main` só acontece se os dois passarem. Os testes da interface são rodados localmente.

## Decisões técnicas

O projeto passou por três versões, e o ambiente corporativo pesou em cada mudança:

1. **Python + AutoHotkey.** O orquestrador era em Python (FastAPI), com interface em React, e os bots em AutoHotkey.
   Exigia Python e Node, que não existiam nas máquinas dos operadores.
2. **Go.** Um executável único, sem nada para instalar. Funcionava, mas os bloqueios de segurança do ambiente não
   deixavam abrir executáveis desconhecidos. O código está em [`_versao_go/`](_versao_go/README.md).
3. **AutoHotkey v2 (atual).** Por causa dessas limitações, escolhi reescrever o motor na linguagem que os bots já
   usavam, com a interface em WebView2. As regras de negócio e o formato da API foram mantidos.

As escolhas principais estão registradas com contexto, alternativas e consequências:

- [Privacidade por padrão](_versao_go/docs/adr/0003-privacidade-por-padrao.md)
- [Troca de arquivos com escrita atômica](_versao_go/docs/adr/0006-handoff-com-escrita-atomica.md)
- [Canal de comandos e painel descrito por esquema](app/docs/adr/0007-canal-bidirecional-e-painel.md)
- [Dados reais só em memória no painel ao vivo](app/docs/adr/0008-excecao-de-privacidade-do-painel.md)

## Estrutura do repositório

```text
app/
  Orchestrator.ahk     janela e inicialização
  atualizar.ahk        atualização automática
  lib/core/            motor: execução, protocolo, armazenamento, máscara, cofre
  lib/vendor/          bibliotecas de terceiros
  web/                 interface, sem framework e sem etapa de build
  tests/               testes do motor e da interface
  docs/                contratos e decisões técnicas
bots/
  _sdk/                SDK para AutoHotkey (e Python, sem painel)
  _exemplos/           bots de exemplo
config/                ajustes do aplicativo e cadeias
_versao_go/            versão anterior, em Go
```

## Créditos

A integração com o WebView2 usa a [ahk2_lib](https://github.com/thqby/ahk2_lib), de thqby
([licença](app/lib/vendor/LICENSE-ahk2_lib.txt)).
