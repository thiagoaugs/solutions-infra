#!/usr/bin/env bash
# SÓ SANDBOX (homologação): aprova no Asaas a subconta de uma empresa do Swell Go. No sandbox ninguém analisa os
# documentos e a subconta ficaria "em análise" para sempre. Pede ao pagamentos-api (rota aprovar-sandbox, que recusa
# quando o Asaas é o de produção), com o token de serviço do Swell Go, pela rede interna da VM.
# Chamado pelo "bash vm/vm.sh homologacao aprovar-subconta <empresa>". Depois, no painel do Swell Go:
# Empresa > pagamento online > "Conferir agora".
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"
ENV="$VMDIR/.env"
EMPRESA="${1:?informe o id da empresa do Swell Go}"
[[ "$EMPRESA" =~ ^[0-9]+$ ]] || { echo "Id de empresa inválido: $EMPRESA" >&2; exit 1; }
valor() { grep "^$1=" "$ENV" | tail -n 1 | cut -d= -f2-; }
[[ "$(valor AMBIENTE)" != producao ]] || { echo "Só no sandbox (homologação)." >&2; exit 1; }

# token de service account do cliente swellgo-api (o mesmo que a swellgo-api usa para chamar o pagamentos-api)
TOKEN=$(curl -fsS "https://$(valor HOST_AUTH)/realms/swellgo/protocol/openid-connect/token" \
  -d grant_type=client_credentials -d client_id=swellgo-api --data-urlencode "client_secret=$(valor SWELLGO_KC_API_SECRET)" \
  | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')
[[ -n "$TOKEN" ]] || { echo "Não consegui o token do Keycloak (realm swellgo, cliente swellgo-api)." >&2; exit 1; }

# o pagamentos-api só existe na rede interna do compose: a chamada sai de um contêiner nela
export TOKEN
docker run --rm --network solutions_default -e TOKEN --entrypoint sh curlimages/curl:8.11.1 -c \
  "curl -sS -w '\nHTTP %{http_code}\n' -X POST -H \"Authorization: Bearer \$TOKEN\" \
     http://pagamentos-api:8080/api/recebedores/$EMPRESA/aprovar-sandbox"
echo 'Agora, no painel do Swell Go: Empresa > pagamento online > "Conferir agora".'
