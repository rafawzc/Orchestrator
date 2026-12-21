# Atualização automática

Quem recebeu a pasta do Orchestrator recebe as versões novas sozinho, sem ninguém reenviar arquivos.
A fonte é a página de releases do GitHub (repositório público, sem token).

## Publicar uma versão

1. Faça o merge das mudanças na `main` (PR com CI verde).
2. Crie uma tag anotada na `main` e envie:

   ```
   git switch main && git pull
   git tag -a v3.1.0 -m "Novidades da versão" -m "- item 1" -m "- item 2"
   git push origin v3.1.0
   ```

   A mensagem da tag (até 600 caracteres) aparece na pergunta "Atualizar agora?".
3. O workflow `Release` (`.github/workflows/release.yml`) confere que a tag está na `main`,
   monta o pacote com `.github/scripts/empacotar.py` e publica a release com dois arquivos:
   - `Orchestrator-3.1.0.zip`: o app no estado da tag, mais o arquivo `VERSION`;
   - `latest.json`: versão, nome do zip, SHA-256, quantidade de arquivos, total de bytes e notas.

   A release nasce como rascunho e só fica pública com os dois arquivos enviados.

A versão sempre sobe (X.Y.Z); o atualizador nunca instala uma versão mais velha que a instalada.

## O que acontece na máquina de quem usa

`Abrir Orchestrator.vbs` roda `app\atualizar.ahk` e espera antes de abrir o app. O atualizador:

1. Não faz nada se a pasta é um clone do git (tem `.git`) ou se o Orchestrator já está aberto.
2. Baixa `releases/latest/download/latest.json` (até ~5 s; usa o proxy configurado no Windows).
   Sem internet ou com erro, sai quieto e o app abre na versão atual.
3. Se a versão for mais nova que a do arquivo `VERSION` local (pasta sem `VERSION` conta como antiga),
   pergunta. Se a pessoa disser não, pergunta de novo na próxima abertura.
4. Baixa o zip, confere o SHA-256, extrai com o próprio Windows e confere versão e quantidade de arquivos.
5. Troca os itens da release. O que existia vai para `data\atualizacao\anterior\`;
   qualquer falha no meio desfaz a troca e o app abre na versão antiga.
   Se nem a volta atrás der certo, a mensagem mostra onde está a cópia anterior.

Um atualizador roda por vez (mutex `Local\OrchestratorAtualizador`); a pasta de trabalho é `data\atualizacao\tmp`.
A pergunta some sozinha em 5 minutos sem resposta (conta como "não").

| Item | Na atualização |
|---|---|
| `app\`, `bots\_sdk\`, `bots\_exemplos\` | trocados inteiros |
| `VERSION`, `Abrir/Encerrar Orchestrator.vbs`, `bots\LEIA-ME.txt`, `tools\ahk\LEIA-ME.txt` | trocados |
| `config\chains.json`, `config\orchestrator.json` | só criados se faltarem (ajustes locais ficam) |
| bots reais em `bots\`, `data\`, `logs\`, `handoff\`, `assets\` | nunca tocados |

Registro: `data\atualizacao\atualizacao.log`.

## Limites

- `bots\_sdk\` e `bots\_exemplos\` são trocados inteiros: alterações locais neles vão para `data\atualizacao\anterior\`
  e somem na atualização seguinte (só a última cópia é guardada).
- Os bots reais não estão no repositório (credenciais, dados de clientes), então não são atualizados por aqui.
- Proxy por script automático (PAC) não é seguido; nesse caso a verificação falha e o app abre normalmente.
- Cópias distribuídas antes desta funcionalidade não têm o atualizador: precisam receber a pasta uma última vez.
