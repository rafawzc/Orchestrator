"""Monta o pacote de uma release do Orchestrator (usado por .github/workflows/release.yml).

Uso: python3 .github/scripts/empacotar.py <versao> <pasta_saida> [arquivo_de_notas]

Gera na pasta de saida:
  Orchestrator-<versao>.zip  arquivos do app na versao do HEAD + VERSION
  latest.json                manifesto lido por app/atualizar.ahk
O conteudo vem de `git archive HEAD`, entao so entra o que esta versionado.
Detalhes: app/docs/ATUALIZACAO.md.
"""

import hashlib
import io
import json
import re
import subprocess
import sys
import tarfile
import zipfile
from pathlib import Path

VERSAO_RE = re.compile(r"^\d{1,4}\.\d{1,4}\.\d{1,4}$")
MAX_NOTAS = 600

# O que vai para quem recebe a pasta (o resto do repositorio fica de fora).
INCLUIR = [
    "Abrir Orchestrator.vbs",
    "Encerrar Orchestrator.vbs",
    "app",
    "bots/_sdk",
    "bots/_exemplos",
    "bots/LEIA-ME.txt",
    "config",
    "tools/ahk/LEIA-ME.txt",
]
# Dentro do que foi incluido, nao vai para a maquina de producao.
EXCLUIR_PREFIXOS = ("app/tests/",)
# Sem estes o atualizador recusa o pacote (Updater.Required).
OBRIGATORIOS = ("VERSION", "app/Orchestrator.ahk", "app/atualizar.ahk")


def arquivos_do_head() -> dict[str, bytes]:
    tar_bytes = subprocess.run(
        ["git", "archive", "--format=tar", "HEAD", "--", *INCLUIR],
        check=True, capture_output=True,
    ).stdout
    arquivos: dict[str, bytes] = {}
    with tarfile.open(fileobj=io.BytesIO(tar_bytes)) as tar:
        for membro in tar.getmembers():
            if not membro.isfile() or membro.name.startswith(EXCLUIR_PREFIXOS):
                continue
            arquivos[membro.name] = tar.extractfile(membro).read()
    return arquivos


def montar(versao: str, saida: Path, notas: str) -> dict:
    if not VERSAO_RE.fullmatch(versao):
        raise SystemExit(f"versao invalida: {versao!r} (use X.Y.Z)")
    arquivos = arquivos_do_head()
    arquivos["VERSION"] = (versao + "\r\n").encode()
    faltando = [p for p in OBRIGATORIOS if p not in arquivos]
    if faltando:
        raise SystemExit(f"pacote sem arquivos obrigatorios: {faltando}")

    saida.mkdir(parents=True, exist_ok=True)
    nome_zip = f"Orchestrator-{versao}.zip"
    caminho_zip = saida / nome_zip
    with zipfile.ZipFile(caminho_zip, "w", zipfile.ZIP_DEFLATED) as z:
        for nome in sorted(arquivos):
            z.writestr(nome.replace("\\", "/"), arquivos[nome])

    manifesto = {
        "versao": versao,
        "zip": nome_zip,
        "sha256": hashlib.sha256(caminho_zip.read_bytes()).hexdigest(),
        "arquivos": len(arquivos),
        "bytes": sum(len(c) for c in arquivos.values()),
        "notas": notas.strip()[:MAX_NOTAS],
    }
    (saida / "latest.json").write_text(json.dumps(manifesto, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return manifesto


def main() -> None:
    if len(sys.argv) not in (3, 4):
        raise SystemExit(__doc__)
    notas = Path(sys.argv[3]).read_text(encoding="utf-8") if len(sys.argv) == 4 else ""
    manifesto = montar(sys.argv[1], Path(sys.argv[2]), notas)
    print(json.dumps(manifesto, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
