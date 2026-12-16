#!/usr/bin/env bash
# Grava NA VM a chave de API e a carteira (walletId) da conta Asaas da PLATAFORMA, usadas pelo pagamentos-api para
# criar as subcontas das empresas e receber a taxa no split. Chamado pelo "bash vm/vm.sh <ambiente> asaas".
#   homologação: conta do SANDBOX (https://sandbox.asaas.com, Integrações > Chave de API; carteira em Minha Conta)
#   produção:    conta de PRODUÇÃO (https://www.asaas.com), depois de alinhar o modelo da conta com o Asaas
# A chave só passa pelo teclado (não aparece na tela nem na linha de comando) e fica só em vm/.env.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"
ENV="$VMDIR/.env"
[[ -f "$ENV" ]] || { echo "Falta $ENV: rode primeiro vm/instalar.sh (bash vm/vm.sh <ambiente> instalar)" >&2; exit 1; }
AMBIENTE=$(grep '^AMBIENTE=' "$ENV" | cut -d= -f2-)

echo "Asaas da plataforma no ambiente: ${AMBIENTE:-?}"
read -r -s -p "Chave de API (\$aact_...; não aparece ao digitar): " CHAVE; echo
read -r -p "walletId da conta da plataforma: " CARTEIRA
[[ "$CHAVE" == '$aact_'* ]] || { echo "A chave do Asaas começa com \$aact_." >&2; exit 1; }
[[ "$CARTEIRA" =~ ^[0-9a-fA-F-]{36}$ ]] || { echo "O walletId é um UUID (ex.: 0b1c2d3e-...)." >&2; exit 1; }
[[ "$CHAVE" != *\'* ]] || { echo "A chave não pode ter aspas simples." >&2; exit 1; }
if [[ "$AMBIENTE" == producao && "$CHAVE" == *_hmlg_* ]]; then
  echo "Esta parece ser uma chave do SANDBOX (_hmlg_) e o ambiente é a produção." >&2; exit 1
fi
if [[ "$AMBIENTE" != producao && "$CHAVE" == *_prod_* ]]; then
  echo "Esta parece ser uma chave de PRODUÇÃO (_prod_) e o ambiente não é a produção." >&2; exit 1
fi

# Aspas simples: no .env do docker compose o valor fica literal (a chave começa com $, que seria lido como variável)
umask 077
grep -v -E '^(ASAAS_API_KEY|ASAAS_WALLET_PLATAFORMA)=' "$ENV" > "$ENV.tmp" || true
printf "ASAAS_API_KEY='%s'\nASAAS_WALLET_PLATAFORMA=%s\n" "$CHAVE" "$CARTEIRA" >> "$ENV.tmp"
mv "$ENV.tmp" "$ENV"
echo "==> chave e carteira gravadas em $ENV"

bash "$VMDIR/atualizar.sh" pagamentos-api
