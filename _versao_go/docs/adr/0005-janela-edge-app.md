# ADR 0005: Janela via Edge `--app`, em vez de WebView2 embutido

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

A interface é uma página web servida pelo próprio executável. Para parecer um aplicativo (sem barra de
endereço, com ícone próprio), é preciso uma janela. As opções em Go puro são limitadas: bibliotecas de
janela usam CGO ou dependem de WebView2, e o build precisa continuar com `CGO_ENABLED=0` e sem runtime extra.
No Windows corporativo, o Microsoft Edge já está instalado e é atualizado pela própria empresa.

## Decisão

Abrir `msedge.exe --app=http://127.0.0.1:<porta>/login?t=<token> --user-data-dir=data\janela --no-first-run`
(procurando o Edge nos caminhos padrão). Sem Edge, usar o navegador padrão do Windows. Com `-no-window`, nada é aberto.
O perfil em `data\janela` é apagado ao iniciar e ao encerrar (best-effort). A janela não é um processo filho
controlado de forma rígida: o encerramento é feito pelo `POST /api/shutdown` e por `encerrar.bat`.

## Alternativas consideradas

### Alternativa 1: WebView2 embutido (via biblioteca)
- **Prós:** janela própria, controle total.
- **Contras:** exige CGO ou uma biblioteca de terceiros com CGO; depende do runtime WebView2; mais código de janela
  para manter.
- **Por que não:** quebra o build sem dependências.

### Alternativa 2: Abrir no navegador padrão
- **Prós:** nada a fazer.
- **Contras:** aparece barra de endereço e abas; a sessão fica misturada com a navegação do operador.
- **Por que não:** a experiência de app é um requisito; o perfil dedicado (`--user-data-dir`) isola a janela.

### Alternativa 3: Interface em janela de console ou HTA
- **Prós:** leve.
- **Contras:** HTA é obsoleto; console não tem a interface pedida.
- **Por que não:** não atende ao requisito visual.

## Consequências

### Positivas
- Nenhuma dependência de build; usa o Edge que a empresa já tem.
- O perfil dedicado isola cookies e cache da janela do orquestrador.
- O `--app` mantém a interface sem barra de endereço.

### Negativas
- Depende de o Edge (ou do navegador padrão) estar instalado e de o caminho padrão existir.
- `MessageBoxW` é usado para mostrar erros de inicialização; o comportamento real precisa de teste manual no Windows.
- O fechamento da janela não encerra o servidor; é preciso usar `encerrar.bat` ou o botão de encerrar da interface.
