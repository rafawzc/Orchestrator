# ADR 0001: Go em um único .exe, em vez de Python, Node, PowerShell ou Electron

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

O orquestrador roda em um ambiente corporativo Windows onde não há Python nem Node instalados e onde
não se pode instalar software livremente. A versão legada (`_legado_python/`) exigia Python (FastAPI) no backend
e Node (React + Vite) para a interface, o que impedia o uso na máquina do operador. A ferramenta precisa
funcionar com um clique, sem instalação, e ser fácil de entregar e de atualizar.

## Decisão

Reescrever o orquestrador em **Go**, usando **somente a biblioteca padrão**, e gerar um único
`orchestrator.exe` (`CGO_ENABLED=0`, `GOOS=windows`). A interface web (HTML, CSS e JS puro) é embutida no
executável com `embed`, e a janela é aberta pelo Edge (ver ADR 0005).

## Alternativas consideradas

### Alternativa 1: Manter Python (FastAPI) + React
- **Prós:** já existia, ecossistema maduro, produtividade alta.
- **Contras:** exige Python e Node instalados ou um empacotador; dependências pesadas; o operador não consegue rodar.
- **Por que não:** o requisito de não instalar runtime não é atendido.

### Alternativa 2: PowerShell
- **Prós:** já vem no Windows.
- **Contras:** servidor HTTP e SSE mais frágeis; difícil de testar; sem tipagem forte.
- **Por que não:** difícil de manter e testar para um serviço com HTTP, concorrência e persistência.

### Alternativa 3: Electron ou Tauri
- **Prós:** interface de desktop nativa.
- **Contras:** Electron traz Chromium e Node embutidos (executável grande e com superfície de ataque maior);
  Tauri exige toolchain Rust e WebView2 e acrescenta complexidade de build.
- **Por que não:** excessivo para um painel local, e aumenta a superfície de segurança.

## Consequências

### Positivas
- Um único `.exe` de cerca de 7 MB, sem instalação, sem runtime.
- Build reproduzível com `src/build.sh` ou `src/build.bat`; testes com `go test` sem dependências externas.
- Concorrência (goroutines, canais) e HTTP da biblioteca padrão, sem frameworks.

### Negativas
- Chamadas do Windows (Job Object, `MessageBoxW`) são feitas com `syscall.NewLazyDLL`/`NewProc`, sem biblioteca
  externa; isso é mais difícil de ler e de testar em Linux (ver limitações no README).
- Quem mantém precisa saber Go.

### Riscos
- O código Windows só é compilado (`GOOS=windows go vet`) neste ambiente; o comportamento real precisa de teste manual no Windows.
