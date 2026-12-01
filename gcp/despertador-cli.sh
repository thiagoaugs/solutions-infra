#!/usr/bin/env bash
# Atalho para acordar/hibernar um produto num ambiente no GCP (Cloud Shell / Linux / macOS / Git Bash).
#   gcp/despertador-cli.sh swell homologacao acordar [HORAS]   ← liga para testar; hiberna sozinho depois
#   gcp/despertador-cli.sh roots homologacao hibernar
#   gcp/despertador-cli.sh swell producao status
set -euo pipefail
source "$(dirname "$0")/ambiente.sh" "${1:-}" "${2:-}"

ACAO="${3:-status}"
ARGS="$ACAO"
if [[ "$ACAO" == "acordar" ]]; then ARGS="acordar,${4:-$HORAS_EXTRAS_PADRAO}"; fi

echo "[$PRODUTO $AMBIENTE] executando despertador: $ARGS (pode levar alguns minutos ao ligar o banco)..."
gcloud run jobs execute "$PRODUTO-despertador" --project "$PROJETO" --region "$REGIAO" --args="$ARGS" --wait
