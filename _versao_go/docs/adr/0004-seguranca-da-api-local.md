# ADR 0004: Segurança da API local (Host, X-Orch/Origin, token de sessão, cookie com ID separado)

- **Status:** aceita
- **Data:** 2026-12-18

## Contexto

A API controla bots, executa programas no Windows e lê/grava arquivos. Ela escuta em `127.0.0.1`, mas
qualquer site aberto no navegador do operador pode tentar acessar `localhost` (CSRF e DNS rebinding).
Além disso, o processo pode ser iniciado por outro usuário da mesma máquina. O cookie de sessão não pode
carregar o token, porque cookies são enviados automaticamente pelo navegador e podem ser lidos por
scripts se não forem protegidos.

## Decisão

Camadas independentes, todas aplicadas pelo middleware em `internal/web`:

1. **Escuta só em loopback** (`127.0.0.1`).
2. **Anti DNS rebinding:** `Host` precisa ser `127.0.0.1:<porta>` ou `localhost:<porta>`; senão 421/403.
3. **Anti CSRF:** métodos diferentes de GET/HEAD exigem `X-Orch: 1`; se houver `Origin`, precisa ser
   `http(s)://127.0.0.1:<porta>` ou `localhost:<porta>`.
4. **Token de sessão:** 32 bytes de `crypto/rand`, gravados em `data/session.token` (0600) e apagados ao encerrar.
   `GET /login?t=<token>` compara em tempo constante e troca o token por um cookie `orch_session`
   (`HttpOnly; SameSite=Strict; Path=/`) com um **id de sessão aleatório, separado do token**, guardado só em
   memória (até 64 sessões).
5. **Bearer para scripts:** `Authorization: Bearer <token>` vale em `/api/*` (usado pelo `encerrar.bat`). O token
   nunca é aceito na query de `/api/*`.
6. **Cabeçalhos:** CSP restritiva (`default-src 'self'`, `frame-ancestors 'none'`, `form-action 'none'`),
   `nosniff`, `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY`, `Cache-Control: no-store` em `/api/*`.
7. **Limites:** corpo JSON de até 1 MB; upload de até 20 MB; campos desconhecidos rejeitados.

## Alternativas consideradas

### Alternativa 1: Sem autenticação, só loopback
- **Prós:** simples.
- **Contras:** qualquer página aberta no navegador consegue chamar a API (CSRF) e DNS rebinding contorna o loopback.
- **Por que não:** insuficiente para uma API que executa programas.

### Alternativa 2: Token no cookie
- **Prós:** um único segredo.
- **Contras:** o token fica exposto ao navegador e ao JavaScript se o cookie não for `HttpOnly`; vaza se o
  cookie for copiado; não separa credencial de sessão.
- **Por que não:** o cookie guarda um id descartável, e o token fica só no arquivo de 0600.

### Alternativa 3: Login com usuário e senha
- **Prós:** padrão conhecido.
- **Contras:** exige armazenar e gerir senha; o operador é o único usuário local; a troca de token por arquivo
  já é suficiente para o modelo de ameaça.
- **Por que não:** complexidade sem ganho para uma ferramenta de uso local.

## Consequências

### Positivas
- Um site malicioso não consegue chamar a API (sem `X-Orch`, `Origin` ou `Host` válidos).
- Vazamento do cookie não entrega o token, e o token não sai do arquivo local.
- `encerrar.bat` consegue desligar o processo de forma elegante com o Bearer.

### Negativas
- O token fica em arquivo local; quem tem acesso à pasta do orquestrador tem acesso à API.
- O id de sessão some ao reiniciar; é preciso abrir de novo pela janela.
- O limite de 64 sessões e de 10 conexões SSE são valores fixos.
