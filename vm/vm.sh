#!/usr/bin/env bash
# VMs da Roots + Swell (docker compose). Rode no Cloud Shell (já tem o gcloud). <ambiente> = homologacao | producao
#   bash vm/vm.sh <ambiente> criar                 IP fixo, firewall, VM, backups e acesso do GitHub Actions (uma vez)
#   bash vm/vm.sh <ambiente> dns                   registros a criar no DNS do domínio
#   bash vm/vm.sh <ambiente> instalar              gera as senhas na VM e sobe a base (uma vez; pede o e-mail do admin)
#   bash vm/vm.sh <ambiente> configurar            grava na VM o que mudou no <ambiente>.env (domínio, Firebase) e aplica
#   bash vm/vm.sh <ambiente> github                (re)cria o acesso do GitHub Actions e mostra as variáveis
#   bash vm/vm.sh <ambiente> atualizar [serviço..] reaplica configuração e imagens que já estão na VM (não constrói)
#   bash vm/vm.sh <ambiente> voltar <serviço> <v>  volta um serviço para uma versão anterior (ex.: roots-api v1.2.2)
#   bash vm/vm.sh <ambiente> backup                cópia do banco agora (além da diária)
#   bash vm/vm.sh <ambiente> status                estado da VM, dos contêineres e endereços
#   bash vm/vm.sh <ambiente> logs <serviço>        acompanha o log de um contêiner (ex.: logs roots-api)
#   bash vm/vm.sh <ambiente> ssh | ligar | desligar
#   bash vm/vm.sh <ambiente> apagar                apaga VM, IP e firewall (os bancos vão junto; snapshots ficam)
# As imagens das apps são publicadas pelo GitHub Actions de cada repositório (vm/publicar.sh).
# Configuração: vm/homologacao.env e vm/producao.env.
set -euo pipefail
VMDIR="$(cd "$(dirname "$0")" && pwd)"
uso() { sed -n '2,16p' "$0" >&2; exit 2; }
[[ $# -ge 1 && -f "$VMDIR/${1:-}.env" ]] || uso
# shellcheck source=homologacao.env
source "$VMDIR/$1.env"
ACAO="${2:-status}"; shift 2 || shift $#

G=(--project "$PROJETO")
REMOTO=/opt/solutions/solutions-infra/vm
FIREWALL="$VM-web"
POLITICA_SNAPSHOT="$VM-snapshot"
POOL="github-vm"
CONTA_PUSH="vm-push"
na_vm() { gcloud compute ssh "$VM" --zone "$ZONA" "${G[@]}" -- "$@"; }
existe() { "$@" >/dev/null 2>&1; }
passo() { echo; echo "==> $*"; }
conta() { echo "$1@$PROJETO.iam.gserviceaccount.com"; }
ip_fixo() { gcloud compute addresses describe "$NOME_IP" --region "$REGIAO" "${G[@]}" --format='value(address)'; }

# Endereços: roots|swell|auth . [SUBDOMINIO.] DOMINIO; sem DOMINIO, <ip-com-traços>.sslip.io
sufixo() {
  if [[ -n "$DOMINIO" ]]; then echo "${SUBDOMINIO:+$SUBDOMINIO.}$DOMINIO"; else echo "$(ip_fixo | tr . -).sslip.io"; fi
}
enderecos() {
  local s; s=$(sufixo)
  echo "Roots:    https://roots.$s"
  echo "Swell:    https://swell.$s"
  echo "Keycloak: https://auth.$s   (realms roots e praia)"
}
# O que a VM lê dos metadados (vm/atualizar.sh e vm/inicializar.sh). Hosts vazios = a VM usa o sslip.io.
metadados() {
  local h=""; [[ -n "$DOMINIO" ]] && h=$(sufixo)
  echo "solutions-ambiente=$AMBIENTE,solutions-host-roots=${h:+roots.$h},solutions-host-swell=${h:+swell.$h},solutions-host-auth=${h:+auth.$h},solutions-firebase=$FIREBASE_PROJETO,solutions-backup=$([[ $SNAPSHOT_DIAS -gt 0 ]] && echo sim || echo nao)"
}

dns() {
  local ip; ip=$(ip_fixo)
  if [[ -z "$DOMINIO" ]]; then
    echo "Sem DOMINIO em vm/$AMBIENTE.env: os endereços usam sslip.io (nada a fazer no DNS)."
    return
  fi
  echo "No painel de DNS do domínio $DOMINIO, crie estes registros (tipo A, TTL 3600):"
  for n in roots swell auth; do
    printf '  %-28s A  %s\n' "$n${SUBDOMINIO:+.$SUBDOMINIO}" "$ip"
  done
  echo "O HTTPS (Let's Encrypt) sai sozinho assim que o DNS responder com esse IP (confira: nslookup auth${SUBDOMINIO:+.$SUBDOMINIO}.$DOMINIO)."
}

# Acesso do GitHub Actions à VM, sem chave guardada no GitHub (Workload Identity Federation): só a ref permitida
# (homologação: main; produção: tags v*) dos repositórios de GITHUB_REPOS assume a conta de deploy, que só pode ver a
# VM e entrar nela por SSH (OS Login, com sudo).
github() {
  local numero repos repo sufixo_var
  numero=$(gcloud projects describe "$PROJETO" --format='value(projectNumber)')
  read -r -a repos <<< "$GITHUB_REPOS"

  passo "Conta de deploy $(conta "$CONTA_DEPLOY")"
  existe gcloud iam service-accounts describe "$(conta "$CONTA_DEPLOY")" "${G[@]}" || \
    gcloud iam service-accounts create "$CONTA_DEPLOY" --display-name="Deploy da VM ($AMBIENTE) pelo GitHub Actions" "${G[@]}"
  for papel in roles/compute.osAdminLogin roles/compute.viewer; do
    gcloud projects add-iam-policy-binding "$PROJETO" --condition=None --quiet >/dev/null \
      --member="serviceAccount:$(conta "$CONTA_DEPLOY")" --role="$papel"
  done
  # VM com conta de serviço (push): o OS Login exige poder "agir como" ela para entrar
  if existe gcloud iam service-accounts describe "$(conta "$CONTA_PUSH")" "${G[@]}"; then
    gcloud iam service-accounts add-iam-policy-binding "$(conta "$CONTA_PUSH")" "${G[@]}" >/dev/null \
      --member="serviceAccount:$(conta "$CONTA_DEPLOY")" --role=roles/iam.serviceAccountUser
  fi

  passo "Workload Identity Federation para: ${repos[*]} ($GITHUB_REF_CONDICAO)"
  local condicao
  condicao="assertion.repository in [$(printf "'%s'," "${repos[@]}" | sed 's/,$//')] && $GITHUB_REF_CONDICAO"
  existe gcloud iam workload-identity-pools describe "$POOL" --location=global "${G[@]}" || \
    gcloud iam workload-identity-pools create "$POOL" --location=global --display-name="GitHub Actions (VM)" "${G[@]}"
  if existe gcloud iam workload-identity-pools providers describe github --location=global --workload-identity-pool="$POOL" "${G[@]}"; then
    gcloud iam workload-identity-pools providers update-oidc github --location=global --workload-identity-pool="$POOL" \
      --attribute-condition="$condicao" "${G[@]}" >/dev/null
  else
    gcloud iam workload-identity-pools providers create-oidc github --location=global --workload-identity-pool="$POOL" \
      --issuer-uri="https://token.actions.githubusercontent.com" \
      --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository" \
      --attribute-condition="$condicao" "${G[@]}"
  fi
  for repo in "${repos[@]}"; do
    gcloud iam service-accounts add-iam-policy-binding "$(conta "$CONTA_DEPLOY")" --role=roles/iam.workloadIdentityUser "${G[@]}" \
      --member="principalSet://iam.googleapis.com/projects/$numero/locations/global/workloadIdentityPools/$POOL/attribute.repository/$repo" \
      >/dev/null
  done

  sufixo_var=$(echo "$AMBIENTE" | tr '[:lower:]' '[:upper:]')
  echo
  echo "Em CADA repositório (${repos[*]}):"
  echo "  Settings > Secrets and variables > Actions > Variables > New repository variable"
  echo "  VM_WIF_PROVIDER_$sufixo_var = projects/$numero/locations/global/workloadIdentityPools/$POOL/providers/github"
  echo "  VM_DEPLOYER_SA_$sufixo_var  = $(conta "$CONTA_DEPLOY")"
  echo "  DEPLOY_VM = true   (uma vez só: liga a publicação nas VMs)"
}

case "$ACAO" in
  criar)
    passo "APIs (Compute Engine, OS Login e as do acesso sem chave do GitHub)"
    gcloud services enable compute.googleapis.com oslogin.googleapis.com iam.googleapis.com \
      iamcredentials.googleapis.com sts.googleapis.com "${G[@]}"

    passo "IP fixo $NOME_IP"
    existe gcloud compute addresses describe "$NOME_IP" --region "$REGIAO" "${G[@]}" || \
      gcloud compute addresses create "$NOME_IP" --region "$REGIAO" "${G[@]}"

    passo "Rede e firewall (80/443 abertos para as apps; 22 para o gcloud compute ssh)"
    existe gcloud compute networks describe default "${G[@]}" || \
      gcloud compute networks create default --subnet-mode=auto "${G[@]}"
    existe gcloud compute firewall-rules describe "$FIREWALL" "${G[@]}" || \
      gcloud compute firewall-rules create "$FIREWALL" --network default --direction INGRESS \
        --allow tcp:22,tcp:80,tcp:443,udp:443 --target-tags "$VM" "${G[@]}"

    # Push do app Android: a VM roda com uma conta de serviço que só pode enviar push no projeto Firebase
    CONTA_VM=(--no-service-account --no-scopes)
    if [[ -n "$FIREBASE_PROJETO" ]]; then
      passo "Conta de serviço da VM para o push (Firebase Cloud Messaging em $FIREBASE_PROJETO)"
      existe gcloud iam service-accounts describe "$(conta "$CONTA_PUSH")" "${G[@]}" || \
        gcloud iam service-accounts create "$CONTA_PUSH" --display-name="Push do Swell (FCM) a partir da VM" "${G[@]}"
      gcloud projects add-iam-policy-binding "$FIREBASE_PROJETO" --condition=None --quiet >/dev/null \
        --member="serviceAccount:$(conta "$CONTA_PUSH")" --role=roles/firebasecloudmessaging.admin
      CONTA_VM=(--service-account="$(conta "$CONTA_PUSH")" --scopes=cloud-platform)
    fi

    PROV=(--provisioning-model="$PROVISIONAMENTO")
    # Spot: o Google pode desligá-la quando precisar da capacidade (STOP: os dados ficam). STANDARD: Free Tier/produção.
    [[ "$PROVISIONAMENTO" == SPOT ]] && PROV+=(--instance-termination-action=STOP)

    passo "VM $VM ($MAQUINA $PROVISIONAMENTO, disco ${DISCO_GB} GB $DISCO_TIPO, $ZONA)"
    if ! existe gcloud compute instances describe "$VM" --zone "$ZONA" "${G[@]}"; then
      # OS Login: o acesso SSH é pelo IAM (você e a conta de deploy do GitHub), sem chaves soltas nos metadados.
      gcloud compute instances create "$VM" --zone "$ZONA" "${G[@]}" \
        --machine-type "$MAQUINA" "${PROV[@]}" \
        --image-family=debian-12 --image-project=debian-cloud \
        --boot-disk-size="${DISCO_GB}GB" --boot-disk-type="$DISCO_TIPO" \
        --address="$(ip_fixo)" --tags="$VM" \
        "${CONTA_VM[@]}" \
        --metadata="enable-oslogin=TRUE,$(metadados)" \
        --metadata-from-file=startup-script="$VMDIR/inicializar.sh"
    else
      gcloud compute instances add-metadata "$VM" --zone "$ZONA" "${G[@]}" --metadata="$(metadados)"
    fi

    if [[ "$SNAPSHOT_DIAS" -gt 0 ]]; then
      passo "Backup: snapshot diário do disco às 3h (Brasília), guardado por $SNAPSHOT_DIAS dias"
      existe gcloud compute resource-policies describe "$POLITICA_SNAPSHOT" --region "$REGIAO" "${G[@]}" || \
        gcloud compute resource-policies create snapshot-schedule "$POLITICA_SNAPSHOT" --region "$REGIAO" "${G[@]}" \
          --daily-schedule --start-time=06:00 --max-retention-days="$SNAPSHOT_DIAS" \
          --on-source-disk-delete=keep-auto-snapshots --storage-location="$REGIAO"
      gcloud compute disks add-resource-policies "$VM" --zone "$ZONA" "${G[@]}" \
        --resource-policies="$POLITICA_SNAPSHOT" 2>/dev/null || true   # já anexada: segue
    fi

    github
    echo
    dns
    echo
    echo "VM criada. Ela instala o Docker sozinha (alguns minutos). Depois: bash vm/vm.sh $AMBIENTE instalar"
    ;;

  dns)
    dns
    ;;

  configurar)
    gcloud compute instances add-metadata "$VM" --zone "$ZONA" "${G[@]}" --metadata="$(metadados)"
    na_vm "sudo bash $REMOTO/atualizar.sh"
    ;;

  github)
    github
    ;;

  instalar)
    echo "Esperando a VM terminar de instalar o Docker e clonar o solutions-infra (até 15 min)..."
    ERRO_SSH=$(mktemp)
    pronta=""
    for i in $(seq 1 60); do
      # pronta = entrou por SSH e achou Docker e o solutions-infra; senão mostra o porquê
      situacao=$(na_vm "if ! command -v docker >/dev/null; then echo 'instalando o Docker'; \
        elif [ ! -f $REMOTO/instalar.sh ]; then echo 'clonando o solutions-infra'; else echo pronta; fi" 2>"$ERRO_SSH") \
        || situacao="SSH falhou: $(grep -v '^ *$' "$ERRO_SSH" | tail -n 1)"
      situacao=${situacao//$'\r'/}   # o SSH pode devolver a linha com \r no fim
      [[ "$situacao" == *pronta* ]] && { pronta=1; break; }
      echo "  [$i/60] $situacao"
      sleep 15
    done
    rm -f "$ERRO_SSH"
    [[ -n "$pronta" ]] || { echo "A VM não ficou pronta. Veja o log da inicialização:
  gcloud compute instances get-serial-port-output $VM --zone $ZONA ${G[*]} | grep startup-script | tail -40" >&2; exit 1; }
    na_vm -t "sudo bash $REMOTO/instalar.sh"
    ;;

  atualizar)
    na_vm "sudo bash $REMOTO/atualizar.sh $*"
    ;;

  voltar)
    [[ $# -eq 2 ]] || { echo "Uso: bash vm/vm.sh $AMBIENTE voltar <serviço> <versão>   (versões: bash vm/vm.sh $AMBIENTE status)" >&2; exit 1; }
    na_vm "sudo docker tag solutions/$1:$2 solutions/$1:latest && sudo bash $REMOTO/atualizar.sh $1"
    ;;

  backup)
    na_vm "sudo bash $REMOTO/backup.sh"
    ;;

  ligar)
    gcloud compute instances start "$VM" --zone "$ZONA" "${G[@]}"
    echo "Ligada. As apps sobem sozinhas em alguns minutos."
    enderecos
    ;;

  desligar)
    gcloud compute instances stop "$VM" --zone "$ZONA" "${G[@]}"
    ;;

  status)
    ESTADO=$(gcloud compute instances describe "$VM" --zone "$ZONA" "${G[@]}" --format='value(status)')
    echo "VM $VM ($AMBIENTE): $ESTADO"
    enderecos
    if [[ "$ESTADO" == RUNNING ]]; then
      na_vm "cd $REMOTO && sudo docker compose ps --format 'table {{.Service}}\t{{.Status}}' && echo &&
             sudo docker image ls 'solutions/*' --format '{{.Repository}}:{{.Tag}}  {{.CreatedSince}}' && echo && free -m" || true
    fi
    ;;

  logs)
    [[ -n "${1:-}" ]] || { echo "Informe o serviço, ex.: bash vm/vm.sh $AMBIENTE logs roots-api" >&2; exit 1; }
    na_vm -t "cd $REMOTO && sudo docker compose logs --tail 200 -f $1"
    ;;

  ssh)
    na_vm
    ;;

  apagar)
    echo "Isto APAGA a VM $VM ($AMBIENTE) com os bancos, o IP fixo e o firewall. Os snapshots ficam (apague no console)."
    read -r -p "Digite o nome da VM para confirmar: " CONFIRMA
    [[ "$CONFIRMA" == "$VM" ]] || { echo "Cancelado."; exit 1; }
    gcloud compute instances delete "$VM" --zone "$ZONA" "${G[@]}" --quiet || true
    gcloud compute addresses delete "$NOME_IP" --region "$REGIAO" "${G[@]}" --quiet || true
    gcloud compute firewall-rules delete "$FIREWALL" "${G[@]}" --quiet || true
    echo "A conta de deploy e o Workload Identity (gratuitos) ficam; apague no console se quiser."
    ;;

  *)
    uso
    ;;
esac
