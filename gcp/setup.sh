#!/usr/bin/env bash
# Criação ÚNICA da infraestrutura de UM produto em UM ambiente no GCP. Cada produto (swell, roots) tem um projeto
# GCP por ambiente: dados, senhas, permissões, custos e horários totalmente separados.
# Rode no Cloud Shell (já tem gcloud, docker, node e envsubst):
#   1. ajuste gcp/ambientes/<produto>-<ambiente>.env (PROJETO, ADMIN_EMAIL, REPOS_GITHUB...)
#   2. bash gcp/setup.sh <swell|roots> <homologacao|producao> [owner/repo ...]
#      (repositórios do GitHub que podem publicar, somados aos de REPOS_GITHUB: a API e o frontend do produto)
#   3. bash gcp/deploy.sh <produto> <ambiente>  (backend) e, no repositório do frontend, o deploy das telas
# Faça primeiro a homologação, depois a produção. É seguro rodar de novo: só cria o que falta.
set -euo pipefail
cd "$(dirname "$0")"
source ./ambiente.sh "${1:-}" "${2:-}"
shift 2
# shellcheck disable=SC2206  # lista separada por espaço no .env
REPOS=($REPOS_GITHUB "$@")
echo "Produto: $PRODUTO | ambiente: $AMBIENTE (projeto $PROJETO)"
gcloud config set project "$PROJETO" >/dev/null
NUMERO=$(gcloud projects describe "$PROJETO" --format='value(projectNumber)')
passo() { echo; echo "==> $*"; }
existe() { "$@" >/dev/null 2>&1; }
senha() { openssl rand -hex 24; }   # só letras/números (vai dentro de SQL e variáveis)
SA_API="$PRODUTO-api"; SA_KEYCLOAK="$PRODUTO-keycloak"; SA_DESPERTADOR="$PRODUTO-despertador"; SA_DEPLOYER="$PRODUTO-deployer"

passo "Ativando APIs"
gcloud services enable run.googleapis.com sqladmin.googleapis.com compute.googleapis.com \
  servicenetworking.googleapis.com secretmanager.googleapis.com artifactregistry.googleapis.com \
  cloudscheduler.googleapis.com iamcredentials.googleapis.com firebasehosting.googleapis.com \
  firebase.googleapis.com sts.googleapis.com fcm.googleapis.com cloudbuild.googleapis.com

passo "Rede privada (o banco não terá IP público)"
FAIXA_SQL="$PRODUTO-sql-range"
existe gcloud compute networks describe "$REDE" || gcloud compute networks create "$REDE" --subnet-mode=custom
existe gcloud compute networks subnets describe "$SUBREDE" --region "$REGIAO" || \
  gcloud compute networks subnets create "$SUBREDE" --network "$REDE" --region "$REGIAO" --range "$SUBREDE_FAIXA"
existe gcloud compute addresses describe "$FAIXA_SQL" --global || \
  gcloud compute addresses create "$FAIXA_SQL" --global --purpose=VPC_PEERING --prefix-length=20 --network "$REDE"
gcloud services vpc-peerings connect --service=servicenetworking.googleapis.com \
  --ranges="$FAIXA_SQL" --network "$REDE" 2>/dev/null || \
gcloud services vpc-peerings update --service=servicenetworking.googleapis.com \
  --ranges="$FAIXA_SQL" --network "$REDE" --force

passo "Segredos (senhas aleatórias no Secret Manager)"
criar_segredo() {   # nome valor
  if ! existe gcloud secrets describe "$1"; then
    printf '%s' "$2" | gcloud secrets create "$1" --replication-policy=automatic --data-file=-
  fi
}
criar_segredo db-owner-password "$(senha)"
criar_segredo db-app-password "$(senha)"
criar_segredo db-keycloak-password "$(senha)"
criar_segredo keycloak-bootstrap-password "$(senha)"
criar_segredo keycloak-api-client-secret "$(senha)"
criar_segredo admin-senha-inicial "$(openssl rand -hex 8)"
SEGREDOS_API=(db-app-password db-owner-password keycloak-api-client-secret)

if [[ "$PRODUTO" == swell ]]; then
  # Chaves VAPID do Web Push (app web da equipe das barracas), geradas uma vez: P-256 em base64url
  # (pública = ponto não comprimido de 65 bytes; privada = número d de 32 bytes).
  # Trocar as chaves invalida os avisos já ativados: cada celular precisa ativar de novo.
  if ! existe gcloud secrets describe webpush-chave-privada; then
    b64url() { base64 | tr -d '=\n' | tr '/+' '_-'; }
    pem="$(mktemp)"
    openssl ecparam -name prime256v1 -genkey -noout -out "$pem"
    criar_segredo webpush-chave-privada "$(openssl ec -in "$pem" -outform DER 2>/dev/null | tail -c +8 | head -c 32 | b64url)"
    criar_segredo webpush-chave-publica "$(openssl ec -in "$pem" -pubout -outform DER 2>/dev/null | tail -c 65 | b64url)"
    rm -f "$pem"
  fi
  SEGREDOS_API+=(webpush-chave-publica webpush-chave-privada)
fi
segredo() { gcloud secrets versions access latest --secret "$1"; }

if [[ "$SQL_BACKUPS" == "sim" ]]; then
  # backups diários às 7h30 de Brasília, 14 dias, e o banco não pode ser excluído por engano
  OPCOES_BANCO=(--backup-start-time=10:30 --retained-backups-count=14 --deletion-protection)
else
  OPCOES_BANCO=(--no-backup)   # homologação: dados de teste, sem custo de backup
fi
passo "Cloud SQL (PostgreSQL 16, $SQL_TIER, IP privado, backups: $SQL_BACKUPS)"
if ! existe gcloud sql instances describe "$INSTANCIA_SQL"; then
  gcloud sql instances create "$INSTANCIA_SQL" --database-version=POSTGRES_16 --edition=enterprise \
    --tier="$SQL_TIER" --region "$REGIAO" --availability-type=zonal \
    --storage-type=SSD --storage-size=10 --storage-auto-increase \
    --network="projects/$PROJETO/global/networks/$REDE" --no-assign-ip --ssl-mode=ENCRYPTED_ONLY \
    "${OPCOES_BANCO[@]}" \
    --maintenance-window-day=SUN --maintenance-window-hour=7 \
    --root-password="$(senha)"
fi
# Banco da aplicação (nome usado no código: praia | roots) e o do Keycloak
for banco in "$APP" keycloak; do
  existe gcloud sql databases describe "$banco" --instance "$INSTANCIA_SQL" || gcloud sql databases create "$banco" --instance "$INSTANCIA_SQL"
done
# <app>_owner: dono do schema (Flyway). <app>_app (usuário da aplicação, sujeito ao RLS) é criado pelo
# próprio Flyway na 1ª subida da API, com a senha do segredo db-app-password.
usuario_sql() {   # nome segredo-da-senha
  gcloud sql users list --instance "$INSTANCIA_SQL" --format='value(name)' | grep -qx "$1" || \
    gcloud sql users create "$1" --instance "$INSTANCIA_SQL" --password="$(segredo "$2")"
}
usuario_sql "${APP}_owner" db-owner-password
usuario_sql keycloak db-keycloak-password

passo "Contas de serviço (menor privilégio)"
conta() { existe gcloud iam service-accounts describe "$1@$PROJETO.iam.gserviceaccount.com" || \
          gcloud iam service-accounts create "$1" --display-name "$2"; }
conta "$SA_API" "API $PRODUTO (Cloud Run)"
conta "$SA_KEYCLOAK" "Keycloak $PRODUTO (Cloud Run)"
conta "$SA_DESPERTADOR" "Despertador: hiberna/acorda o ambiente"
conta "$SA_DEPLOYER" "Deploy pelo GitHub Actions"
SA() { echo "$1@$PROJETO.iam.gserviceaccount.com"; }

# Conta de serviço recém-criada leva alguns segundos para valer no IAM ("does not exist"), e duas mudanças de
# permissão ao mesmo tempo no projeto podem conflitar. Nesses casos, espera e tenta de novo (até ~2 minutos).
tentar() {
  local i saida
  for i in $(seq 1 12); do
    if saida=$("$@" 2>&1); then return 0; fi
    case "$saida" in
      *"does not exist"*|*"concurrent"*|*"ABORTED"*|*"409"*)
        echo "   aguardando o IAM do Google atualizar (tentativa $i de 12)..."; sleep "${ESPERA_IAM:-10}" ;;
      *) echo "$saida" >&2; return 1 ;;
    esac
  done
  echo "$saida" >&2
  return 1
}
papel_projeto() { tentar gcloud projects add-iam-policy-binding "$PROJETO" --member="serviceAccount:$(SA "$1")" --role="$2" --condition=None; }

# API e Keycloak: só leem os próprios segredos
for s in "${SEGREDOS_API[@]}"; do
  tentar gcloud secrets add-iam-policy-binding "$s" --member="serviceAccount:$(SA "$SA_API")" --role=roles/secretmanager.secretAccessor
done
for s in db-keycloak-password keycloak-bootstrap-password keycloak-api-client-secret admin-senha-inicial; do
  tentar gcloud secrets add-iam-policy-binding "$s" --member="serviceAccount:$(SA "$SA_KEYCLOAK")" --role=roles/secretmanager.secretAccessor
done
if [[ "$PRODUTO" == swell ]]; then
  # API do Swell: envia push de pedido novo para o app Android da equipe
  papel_projeto "$SA_API" roles/firebasecloudmessaging.admin
fi
# Despertador: liga/desliga o banco e ajusta instâncias mínimas dos serviços
papel_projeto "$SA_DESPERTADOR" roles/cloudsql.editor
papel_projeto "$SA_DESPERTADOR" roles/run.developer
for alvo in "$SA_API" "$SA_KEYCLOAK"; do
  tentar gcloud iam service-accounts add-iam-policy-binding "$(SA "$alvo")" \
    --member="serviceAccount:$(SA "$SA_DESPERTADOR")" --role=roles/iam.serviceAccountUser
done
# Deployer (CI): publica imagens, serviços, job, agendamento e Firebase Hosting
for p in roles/run.admin roles/artifactregistry.writer roles/cloudsql.viewer roles/cloudscheduler.admin \
         roles/firebasehosting.admin roles/serviceusage.serviceUsageConsumer; do
  papel_projeto "$SA_DEPLOYER" "$p"
done
for alvo in "$SA_API" "$SA_KEYCLOAK" "$SA_DESPERTADOR"; do
  tentar gcloud iam service-accounts add-iam-policy-binding "$(SA "$alvo")" \
    --member="serviceAccount:$(SA "$SA_DEPLOYER")" --role=roles/iam.serviceAccountUser
done

passo "Artifact Registry (imagens)"
existe gcloud artifacts repositories describe "$PRODUTO" --location "$REGIAO" || \
  gcloud artifacts repositories create "$PRODUTO" --repository-format=docker --location "$REGIAO"
# Despertador: mudar a instância mínima cria uma revisão nova do serviço, e o Cloud Run exige que quem faz a mudança
# consiga ler a imagem. Só leitura, e só neste repositório de imagens.
tentar gcloud artifacts repositories add-iam-policy-binding "$PRODUTO" --location "$REGIAO" \
  --member="serviceAccount:$(SA "$SA_DESPERTADOR")" --role=roles/artifactregistry.reader

# Cloud Build (deploy pelo Cloud Shell monta as imagens dentro do Google): em projetos novos ele roda com a conta
# padrão do Compute, que precisa ler o código enviado, gravar a imagem no registro e escrever o log do build.
CONTA_BUILD="$NUMERO-compute@developer.gserviceaccount.com"
for p in roles/artifactregistry.writer roles/storage.objectViewer roles/logging.logWriter; do
  tentar gcloud projects add-iam-policy-binding "$PROJETO" --member="serviceAccount:$CONTA_BUILD" --role="$p" --condition=None
done

passo "Firebase Hosting (ativa o Firebase no mesmo projeto; as telas ficam no site padrão $PROJETO.web.app)"
curl -s -X POST -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  "https://firebase.googleapis.com/v1beta1/projects/$PROJETO:addFirebase" >/dev/null \
  || echo "(não foi possível ativar automaticamente: ative em https://console.firebase.google.com escolhendo este projeto)"

if [[ ${#REPOS[@]} -gt 0 ]]; then
  passo "Deploy sem chave pelo GitHub Actions (Workload Identity Federation) para: ${REPOS[*]}"
  # a lista substitui a anterior: informe sempre TODOS os repositórios do produto (melhor: em REPOS_GITHUB no .env)
  # só os repositórios informados e só a branch/tag permitida neste ambiente (main → homologação, tag v* → produção)
  CONDICAO="assertion.repository in [$(printf "'%s'," "${REPOS[@]}" | sed 's/,$//')] && $GITHUB_REF_CONDICAO"
  existe gcloud iam workload-identity-pools describe github --location=global || \
    gcloud iam workload-identity-pools create github --location=global --display-name="GitHub Actions"
  if existe gcloud iam workload-identity-pools providers describe github --location=global --workload-identity-pool=github; then
    gcloud iam workload-identity-pools providers update-oidc github --location=global --workload-identity-pool=github \
      --attribute-condition="$CONDICAO" >/dev/null
  else
    gcloud iam workload-identity-pools providers create-oidc github --location=global --workload-identity-pool=github \
      --issuer-uri="https://token.actions.githubusercontent.com" \
      --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository" \
      --attribute-condition="$CONDICAO"
  fi
  for repo in "${REPOS[@]}"; do
    tentar gcloud iam service-accounts add-iam-policy-binding "$(SA "$SA_DEPLOYER")" --role=roles/iam.workloadIdentityUser \
      --member="principalSet://iam.googleapis.com/projects/$NUMERO/locations/global/workloadIdentityPools/github/attribute.repository/$repo"
  done
  echo
  SUFIXO="$(echo "$AMBIENTE" | tr '[:lower:]' '[:upper:]')"
  echo "Nos repositórios do GitHub deste produto (API e frontend):"
  echo "  Settings > Secrets and variables > Actions > Variables > New repository variable"
  echo "  GCP_PROJETO_$SUFIXO      = $PROJETO"
  echo "  GCP_WIF_PROVIDER_$SUFIXO = projects/$NUMERO/locations/global/workloadIdentityPools/github/providers/github"
  echo "  GCP_DEPLOYER_SA_$SUFIXO  = $(SA "$SA_DEPLOYER")"
  echo "  DEPLOY_GCP = true   (uma vez só, liga os deploys)"
  echo "E, só no repositório da API, o segredo INFRA_REPO_TOKEN (token com leitura do solutions-infra)."
fi

passo "Pronto. Próximo passo: bash gcp/deploy.sh $PRODUTO $AMBIENTE"
USUARIO_ADMIN="master"; [[ "$PRODUTO" == swell ]] && USUARIO_ADMIN="admin"
echo "Senha inicial do usuário '$USUARIO_ADMIN' (troca obrigatória no 1º login):"
echo "  gcloud secrets versions access latest --secret admin-senha-inicial --project $PROJETO"
