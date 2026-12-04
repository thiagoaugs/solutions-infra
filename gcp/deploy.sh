#!/usr/bin/env bash
# Deploy do backend de um produto num ambiente: imagens → despertador + agendamento → Keycloak → API.
# Cada produto (swell, roots) tem projeto GCP próprio por ambiente; nada é compartilhado entre eles.
# As telas (Angular, Firebase Hosting) são publicadas pelo repositório de frontend do produto.
# Uso: bash gcp/deploy.sh <swell|roots> <homologacao|producao>
#   API_DIR = pasta do código da API, de onde sai a imagem da API.
#             Padrão: a pasta irmã ../solutions-praia-api (swell) ou ../solutions-roots-api (roots).
# O GitHub Actions do repositório da API chama este script: homologação a cada push na main, produção a cada tag v*.
# Se o ambiente estiver hibernado, ele é acordado por 1h antes do deploy (os serviços precisam do banco para subir).
# No CI (GitHub Actions) não: acordar o banco leva até 25 min e o job ficava preso esperando. Lá o workflow já pula
# tudo com o ambiente dormindo; se mesmo assim chegar aqui hibernado, o deploy para na hora com um erro claro.
set -euo pipefail
INFRA="$(cd "$(dirname "$0")/.." && pwd)"
source "$INFRA/gcp/ambiente.sh" "${1:-}" "${2:-}"
case "$PRODUTO" in
  swell) API_PADRAO="$INFRA/../solutions-praia-api" ;;
  roots) API_PADRAO="$INFRA/../solutions-roots-api" ;;
esac

if [[ -n "${CI:-}" ]]; then
  POLITICA_BANCO=$(gcloud sql instances describe "$INSTANCIA_SQL" --project "$PROJETO" --format='value(settings.activationPolicy)')
  if [[ "$POLITICA_BANCO" != "ALWAYS" ]]; then
    echo "::error title=Ambiente dormindo::$PRODUTO $AMBIENTE está hibernado (banco $POLITICA_BANCO). Acorde com gcp/despertador-cli.sh $PRODUTO $AMBIENTE acordar e rode o workflow de novo."
    exit 1
  fi
fi
API_DIR="$(cd "${API_DIR:-$API_PADRAO}" 2>/dev/null && pwd)" || {
  echo "Código da API ($PRODUTO) não encontrado. Informe API_DIR=<pasta da API>" >&2; exit 1; }
[[ -f "$API_DIR/Dockerfile" ]] || { echo "Sem Dockerfile em $API_DIR (é a pasta da API $PRODUTO?)" >&2; exit 1; }
echo "Produto: $PRODUTO | ambiente: $AMBIENTE (projeto $PROJETO) | API: $API_DIR"

# Nome (tag) de cada imagem = versão do código de onde ela sai, para cada deploy construir só o que mudou:
#   - API: commit (homologação) ou versão (produção, TAG=v1.2.3) do repositório da API;
#   - Keycloak e despertador: o conteúdo da PRÓPRIA pasta (hash do git). Um push na API não muda essas pastas, então
#     as imagens são reaproveitadas do registro (sem baixar ~1,5 GB de imagens base nem construir) e o Keycloak não
#     ganha revisão nova (não reinicia).
# Pasta com alterações ainda sem commit ganha um carimbo de hora (nunca reaproveita uma imagem antiga por engano).
versao() {   # repositório [subpasta]
  local v
  if [[ -n "${2:-}" ]]; then v="$(git -C "$1" rev-parse --short=12 "HEAD:$2" 2>/dev/null || true)"
  else v="$(git -C "$1" rev-parse --short HEAD 2>/dev/null || true)"; fi
  v="${v:-$(date +%Y%m%d%H%M%S)}"
  [[ -n "$(git -C "$1" status --porcelain -- "${2:-.}" 2>/dev/null)" ]] && v="$v-mod$(date +%Y%m%d%H%M%S)"
  echo "$v"
}
TAG="${TAG:-$(versao "$API_DIR")}"
REGISTRO="$REGIAO-docker.pkg.dev/$PROJETO/$PRODUTO"
NUMERO=$(gcloud projects describe "$PROJETO" --format='value(projectNumber)')
JOB_DESPERTADOR="$PRODUTO-despertador"
export PRODUTO PROJETO REGIAO REDE SUBREDE ADMIN_EMAIL AMBIENTE MAX_API DADOS_EXEMPLO URL_PUBLICA
export IMAGEM_API="$REGISTRO/$PRODUTO-api:$TAG"
IMAGEM_KEYCLOAK="$REGISTRO/$PRODUTO-keycloak:$(versao "$INFRA" keycloak)"; export IMAGEM_KEYCLOAK
IMAGEM_DESPERTADOR="$REGISTRO/$PRODUTO-despertador:$(versao "$INFRA" gcp/despertador)"
# URL determinística do Cloud Run: https://<serviço>-<número do projeto>.<região>.run.app
export URL_KEYCLOAK="https://$PRODUTO-keycloak-$NUMERO.$REGIAO.run.app"
# declarar e atribuir separado: se o gcloud falhar, o deploy para aqui (com "export x=$(...)" o erro seria engolido)
IP_SQL=$(gcloud sql instances describe "$INSTANCIA_SQL" --project "$PROJETO" --format='value(ipAddresses[0].ipAddress)')
[[ -n "$IP_SQL" ]] || { echo "Não achei o IP privado do banco $INSTANCIA_SQL (rodou o gcp/setup.sh?)" >&2; exit 1; }
export IP_SQL
passo() { echo; echo "==> $*"; }

# Como as imagens são construídas:
#   - cloudbuild (padrão fora do GitHub Actions, ex.: Cloud Shell): só o código sobe; a imagem é montada e guardada
#     dentro da rede do Google. O Cloud Shell limita conexões e o envio de imagens grandes com docker falha
#     ("connection refused" no Artifact Registry).
#   - docker (padrão no GitHub Actions, onde a rede não tem esse limite): build e push com o buildx.
#     O runner do GitHub começa sempre vazio, então o cache das camadas fica no próprio registro (<imagem>:cache):
#     com o pom.xml igual, as dependências do Maven não são baixadas de novo e só o código é compilado.
#   Para escolher à mão: CONSTRUIR_COM=cloudbuild|docker
MODO_BUILD="${CONSTRUIR_COM:-$([[ -n "${CI:-}" ]] && echo docker || echo cloudbuild)}"
passo "Imagens ($TAG, via $MODO_BUILD)"
if [[ "$MODO_BUILD" == docker ]]; then
  gcloud auth configure-docker "$REGIAO-docker.pkg.dev" --quiet
  # o driver padrão do docker não exporta cache para o registro; este (BuildKit em contêiner) exporta
  docker buildx inspect infra >/dev/null 2>&1 || docker buildx create --name infra --driver docker-container >/dev/null
fi

# Build + envio com o cache no registro. Nova tentativa em falha momentânea de rede (o cache faz a 2ª ser rápida).
construir_docker() {   # imagem pasta
  local cache="${1%:*}:cache" i
  for i in 1 2 3; do
    docker buildx build --builder infra --progress=plain --push -t "$1" \
      --cache-from "type=registry,ref=$cache" --cache-to "type=registry,ref=$cache,mode=max" "$2" && return 0
    [[ $i -lt 3 ]] && { echo "   falha ao construir/enviar $1 (tentativa $i de 3); tentando de novo em ${ESPERA_PUSH:-15}s..."; sleep "${ESPERA_PUSH:-15}"; }
  done
  echo "Não foi possível enviar $1. Teste a rede: curl -sI https://$REGIAO-docker.pkg.dev/v2/ (esperado: 401)" >&2
  return 1
}

construir() {   # imagem pasta (com Dockerfile)
  # a mesma versão já está no registro (ex.: deploy repetido depois de uma falha): não constrói de novo
  if gcloud artifacts docker images describe "$1" --project "$PROJETO" >/dev/null 2>&1; then
    echo "   $1 já existe no registro, reaproveitando"
    return 0
  fi
  if [[ "$MODO_BUILD" == docker ]]; then
    construir_docker "$1" "$2"
  else
    gcloud builds submit "$2" --tag "$1" --project "$PROJETO" --quiet
  fi
}
# Keycloak: a imagem leva só o realm deste produto (keycloak/realm-<app>.json, copiado como realm.json)
CONTEXTO_KEYCLOAK="$(mktemp -d)"; trap 'rm -rf "$CONTEXTO_KEYCLOAK"' EXIT
cp "$INFRA/keycloak/Dockerfile" "$CONTEXTO_KEYCLOAK/"
cp "$INFRA/keycloak/realm-$APP.json" "$CONTEXTO_KEYCLOAK/realm.json"

construir "$IMAGEM_API" "$API_DIR"
construir "$IMAGEM_KEYCLOAK" "$CONTEXTO_KEYCLOAK"
construir "$IMAGEM_DESPERTADOR" "$INFRA/gcp/despertador"

passo "Despertador (Cloud Run Job) e agendamento a cada 15 min"
gcloud run jobs deploy "$JOB_DESPERTADOR" --project "$PROJETO" --region "$REGIAO" --image "$IMAGEM_DESPERTADOR" \
  --service-account "$PRODUTO-despertador@$PROJETO.iam.gserviceaccount.com" \
  --task-timeout=40m --max-retries=0 --cpu=1 --memory=512Mi \
  --set-env-vars="^@^PROJETO=$PROJETO@REGIAO=$REGIAO@INSTANCIA_SQL=$INSTANCIA_SQL@SERVICOS=$SERVICOS_SEMPRE_PRONTOS@MIN_INSTANCIAS=$MIN_INSTANCIAS@HORA_ACORDAR=$HORA_ACORDAR@HORA_HIBERNAR=$HORA_HIBERNAR@DIAS=$DIAS@FUSO=$FUSO" \
  --quiet
URI_JOB="https://run.googleapis.com/v2/projects/$PROJETO/locations/$REGIAO/jobs/$JOB_DESPERTADOR:run"
AGENDA=(--location "$REGIAO" --schedule="*/15 * * * *" --time-zone="$FUSO" --uri="$URI_JOB" --http-method=POST
        --oauth-service-account-email="$PRODUTO-despertador@$PROJETO.iam.gserviceaccount.com" --project "$PROJETO")
gcloud scheduler jobs update http "$JOB_DESPERTADOR" "${AGENDA[@]}" --quiet 2>/dev/null || \
  gcloud scheduler jobs create http "$JOB_DESPERTADOR" "${AGENDA[@]}" --quiet

if [[ "$(gcloud sql instances describe "$INSTANCIA_SQL" --project "$PROJETO" --format='value(settings.activationPolicy)')" != "ALWAYS" ]]; then
  passo "Ambiente hibernado: acordando por 1h para o deploy"
  gcloud run jobs execute "$JOB_DESPERTADOR" --project "$PROJETO" --region "$REGIAO" --args=acordar,1 --wait
fi

# Preserva a instância mínima atual (definida pelo despertador); serviço novo começa com a do ambiente (MIN_INSTANCIAS)
min_atual() {
  gcloud run services describe "$1" --project "$PROJETO" --region "$REGIAO" --format=json 2>/dev/null \
    | grep -o '"autoscaling.knative.dev/minScale": *"[0-9]*"' | grep -o '[0-9]*"$' | tr -d '"' || true
}
MIN_KEYCLOAK=$(min_atual "$PRODUTO-keycloak"); MIN_KEYCLOAK="${MIN_KEYCLOAK:-$MIN_INSTANCIAS}"; export MIN_KEYCLOAK
MIN_API=$(min_atual "$PRODUTO-api"); MIN_API="${MIN_API:-$MIN_INSTANCIAS}"; export MIN_API
# mesma lista em gcp/testes/verificar.sh
VARS='${PRODUTO} ${AMBIENTE} ${MAX_API} ${DADOS_EXEMPLO} ${PROJETO} ${REGIAO} ${REDE} ${SUBREDE} ${IP_SQL} ${URL_PUBLICA} ${URL_KEYCLOAK} ${ADMIN_EMAIL} ${IMAGEM_API} ${IMAGEM_KEYCLOAK} ${MIN_API} ${MIN_KEYCLOAK}'

implantar() {   # serviço arquivo
  envsubst "$VARS" < "$INFRA/gcp/servicos/$2" > "/tmp/$2"
  gcloud run services replace "/tmp/$2" --project "$PROJETO" --region "$REGIAO" --quiet
  # público: o cliente da praia não faz login, e as telas chamam a API pelo Firebase (a segurança das rotas
  # da equipe, dos alunos e da gestão é o token do Keycloak)
  gcloud run services add-iam-policy-binding "$1" --project "$PROJETO" --region "$REGIAO" \
    --member=allUsers --role=roles/run.invoker --quiet >/dev/null
}
passo "Keycloak ($URL_KEYCLOAK, realm $APP)"
implantar "$PRODUTO-keycloak" keycloak.yaml
passo "API $PRODUTO-api"
implantar "$PRODUTO-api" "$PRODUTO-api.yaml"

passo "Deploy concluído"
echo "API:      $(gcloud run services describe "$PRODUTO-api" --project "$PROJETO" --region "$REGIAO" --format='value(status.url)')"
echo "Keycloak: $URL_KEYCLOAK"
[[ "$PRODUTO" == swell ]] && FRONT=solutions-praia-frontend || FRONT=solutions-roots-frontend
echo "As telas (Angular) são publicadas pelo repositório $FRONT em $URL_PUBLICA"
