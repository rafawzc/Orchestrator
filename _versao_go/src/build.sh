#!/usr/bin/env bash
# Gera ../orchestrator.exe (Windows, sem janela de console, sem dependências).
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-2.0.0}"
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath \
  -ldflags "-s -w -H windowsgui -X main.version=${VERSION}" \
  -o ../orchestrator.exe ./cmd/orchestrator
echo "Gerado: $(cd .. && pwd)/orchestrator.exe"
