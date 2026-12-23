#!/usr/bin/env bash
# VMs da Roots + Swell + Swell Go (docker compose). Rode no Cloud Shell (já tem o gcloud). <ambiente> = homologacao | producao
#   bash vm/vm.sh <ambiente> criar                 IP fixo, firewall, Cloud SQL (produção), VM, backups e acesso do GitHub
#   bash vm/vm.sh <ambiente> dns                   registros a criar no DNS do domínio
#   bash vm/vm.sh <ambiente> instalar              gera as senhas na VM, prepara os bancos e sobe a base (pede o e-mail)
#   bash vm/vm.sh <ambiente> configurar            grava na VM o que mudou no <ambiente>.env (domínio, Firebase) e aplica
#   bash vm/vm.sh <ambiente> github                (re)cria o acesso do GitHub Actions e mostra as variáveis
#   bash vm/vm.sh <ambiente> atualizar [serviço..] reaplica configuração e imagens que já estão na VM (não constrói)
#   bash vm/vm.sh <ambiente> voltar <serviço> <v>  volta um serviço para uma versão anterior (ex.: roots-api v1.2.2)
#   bash vm/vm.sh <ambiente> asaas                 grava na VM a chave e a carteira do Asaas da plataforma (pagamentos-api)
#   bash vm/vm.sh <ambiente> fotos                 bucket das fotos do Swell Go e permissão da VM (pode reiniciar a VM)
#   bash vm/vm.sh <ambiente> traducao              tradução automática dos cadastros do Swell Go (pode reiniciar a VM)
#   bash vm/vm.sh homologacao aprovar-subconta <e> só sandbox: aprova a subconta da empresa <e> do Swell Go no Asaas
#   bash vm/vm.sh <ambiente> backup                cópia do banco agora (além da diária; no Cloud SQL, backup sob demanda)
#   bash vm/vm.sh <ambiente> status                estado da VM, dos contêineres e endereços
#   bash vm/vm.sh <ambiente> logs <serviço>        acompanha o log de um contêiner (ex.: logs roots-api)
#   bash vm/vm.sh <ambiente> ssh | ligar | desligar
#   bash vm/vm.sh <ambiente> apagar                apaga VM, IP e firewall (banco no contêiner vai junto; Cloud SQL e
#                                                  snapshots ficam)
# As imagens das apps são publicadas pelo GitHub Actions de cada repositório (vm/publicar.sh).
# Configuração: vm/homologacao.env e vm/producao.env.
set -euo pipefail
VMDIR="$(cd "$(dirname "$0")" && pwd)"
uso() { sed -n '2,21p' "$0" >&2; exit 2; }
[[ $# -ge 1 && -f "$VMDIR/${1:-}.env" ]] || uso
# shellcheck source=homologacao.env
source "$VMDIR/$1.env"
ACAO="${2:-status}"; shift 2 || shift $#
CLOUDSQL_INSTANCIA="${CLOUDSQL_INSTANCIA:-}"   # vazio = PostgreSQL num contêiner da VM

G=(--project "$PROJETO")
REMOTO=/opt/solutions/solutions-infra/vm
FIREWALL="$VM-web"
POLITICA_SNAPSHOT="$VM-snapshot"
POOL="github-vm"
CONTA_PUSH="vm-push"
# conta de serviço da VM quando ela não tem a do push: só grava no bucket das fotos
CONTA_FOTOS="vm-fotos"
FOTOS_BUCKET="${FOTOS_BUCKET:-}"
TRADUCAO_LIMITE_MENSAL="${TRADUCAO_LIMITE_MENSAL:-}"
TRADUCAO_LIMITE_DIARIO="${TRADUCAO_LIMITE_DIARIO:-}"
na_vm() { gcloud compute ssh "$VM" --zone "$ZONA" "${G[@]}" -- "$@"; }
existe() { "$@" >/dev/null 2>&1; }
passo() { echo; echo "==> $*"; }
conta() { echo "$1@$PROJETO.iam.gserviceaccount.com"; }
ip_fixo() { gcloud compute addresses describe "$NOME_IP" --region "$REGIAO" "${G[@]}" --format='value(address)'; }
# IP privado do Cloud SQL (vazio sem Cloud SQL ou enquanto ele não existe)
ip_banco() {
  [[ -n "$CLOUDSQL_INSTANCIA" ]] || return 0
  gcloud sql instances describe "$CLOUDSQL_INSTANCIA" "${G[@]}" \
    --format='value(ipAddresses.filter("type:PRIVATE").extract(ipAddress).flatten())' 2>/dev/null || true
}

# Endereços: roots|swell|swellgo|auth . [SUBDOMINIO.] DOMINIO; sem DOMINIO, <ip-com-traços>.sslip.io
sufixo() {
  if [[ -n "$DOMINIO" ]]; then echo "${SUBDOMINIO:+$SUBDOMINIO.}$DOMINIO"; else echo "$(ip_fixo | tr . -).sslip.io"; fi
}
# Swell Go no domínio próprio (DOMINIO_SWELLGO): [SUBDOMINIO.] DOMINIO_SWELLGO, ex.: swellgo.com.br e hml.swellgo.com.br.
# Sem DOMINIO_SWELLGO, swellgo.<sufixo> como os outros.
host_swellgo() {
  if [[ -n "${DOMINIO_SWELLGO:-}" ]]; then echo "${SUBDOMINIO:+$SUBDOMINIO.}$DOMINIO_SWELLGO"; else echo "swellgo.$(sufixo)"; fi
}
# Endereços que redirecionam para o do Swell Go (mesmo caminho): o antigo swellgo.<sufixo> e, na produção, o www.
hosts_swellgo_antigos() {
  [[ -n "${DOMINIO_SWELLGO:-}" ]] || return 0
  local l=()
  [[ -n "$DOMINIO" ]] && l+=("swellgo.$(sufixo)")
  [[ -z "$SUBDOMINIO" ]] && l+=("www.$DOMINIO_SWELLGO")
  echo "${l[*]}"
}
enderecos() {
  local s; s=$(sufixo)
  echo "Roots:    https://roots.$s"
  echo "Swell:    https://swell.$s"
  echo "Swell Go: https://$(host_swellgo)/landing/   (app em /app/, portal Itacaré em /itacare/)"
  echo "Keycloak: https://auth.$s   (realms roots, praia e swellgo)"
  echo "Flex:     https://$s   (site institucional)"
  echo "Grafana:  https://monitor.$s   (métricas e alertas, com login; na homologação só com 4 GB, e2-medium)"
  if [[ "$AMBIENTE" != producao ]]; then echo "Painel:   https://painel.$s   (contêineres e logs, com login)"; fi
}
# O que a VM lê dos metadados (vm/atualizar.sh e vm/inicializar.sh). Hosts vazios = a VM usa o sslip.io.
# solutions-db-host: IP privado do Cloud SQL; vazio = PostgreSQL num contêiner da VM.
# solutions-hosts-swellgo-antigos: endereços (separados por espaço) que redirecionam para o do Swell Go.
# solutions-fotos-bucket: bucket das fotos do Swell Go, só depois de criado (vm.sh fotos); vazio = envio de fotos desligado.
# solutions-traducao-projeto e -limite: tradução dos cadastros do Swell Go, só depois do vm.sh traducao; vazio = desligada.
metadados() {
  local h="" sg=""; [[ -n "$DOMINIO" ]] && h=$(sufixo)
  [[ -n "$DOMINIO" || -n "${DOMINIO_SWELLGO:-}" ]] && sg=$(host_swellgo)
  echo "solutions-ambiente=$AMBIENTE,solutions-host-roots=${h:+roots.$h},solutions-host-swell=${h:+swell.$h},solutions-host-swellgo=$sg,solutions-hosts-swellgo-antigos=$(hosts_swellgo_antigos),solutions-host-auth=${h:+auth.$h},solutions-firebase=$FIREBASE_PROJETO,solutions-backup=$([[ $SNAPSHOT_DIAS -gt 0 ]] && echo sim || echo nao),solutions-db-host=$(ip_banco),solutions-fotos-bucket=$(bucket_fotos),$(metadados_traducao)"
}
# O bucket das fotos, se já existe (vazio antes do "vm.sh fotos")
bucket_fotos() {
  [[ -n "$FOTOS_BUCKET" ]] && existe gcloud storage buckets describe "gs://$FOTOS_BUCKET" "${G[@]}" && echo "$FOTOS_BUCKET"
  return 0
}
# Tradução ligada = a API do Google ativa no projeto e a permissão de traduzir, que o "vm.sh traducao" só dá depois da
# confirmação do limite diário
metadados_traducao() {
  local projeto="" limite=""
  if [[ -n "$TRADUCAO_LIMITE_MENSAL" && -n "$(gcloud services list --enabled "${G[@]}" \
      --filter='config.name=translate.googleapis.com' --format='value(config.name)' 2>/dev/null)" \
      && -n "$(gcloud projects get-iam-policy "$PROJETO" --flatten=bindings \
      --filter='bindings.role=roles/cloudtranslate.user' --format='value(bindings.role)' 2>/dev/null)" ]]; then
    projeto=$PROJETO; limite=$TRADUCAO_LIMITE_MENSAL
  fi
  echo "solutions-traducao-projeto=$projeto,solutions-traducao-limite=$limite"
}

# Conta de serviço da VM, em SA_VM. A VM sem nenhuma (sem Firebase) ganha a vm-fotos, o que exige desligá-la por
# alguns minutos. Usada pelas fotos e pela tradução.
conta_da_vm() {
  SA_VM=$(gcloud compute instances describe "$VM" --zone "$ZONA" "${G[@]}" --format='value(serviceAccounts[0].email)')
  [[ -z "$SA_VM" ]] || return 0
  SA_VM=$(conta "$CONTA_FOTOS")
  passo "Conta de serviço $SA_VM para a VM"
  existe gcloud iam service-accounts describe "$SA_VM" "${G[@]}" || \
    gcloud iam service-accounts create "$CONTA_FOTOS" --display-name="Fotos do Swell Go a partir da VM" "${G[@]}"
  # o deploy do GitHub entra por OS Login: precisa poder "agir como" a conta da VM
  if existe gcloud iam service-accounts describe "$(conta "$CONTA_DEPLOY")" "${G[@]}"; then
    gcloud iam service-accounts add-iam-policy-binding "$SA_VM" "${G[@]}" >/dev/null \
      --member="serviceAccount:$(conta "$CONTA_DEPLOY")" --role=roles/iam.serviceAccountUser
  fi
  echo "A VM $VM fica DESLIGADA por alguns minutos para receber a conta de serviço (as apps param nesse tempo)."
  read -r -p "Continuar? Digite sim: " CONFIRMA
  [[ "$CONFIRMA" == sim ]] || { echo "Cancelado. O que já foi criado ficou; rode de novo para terminar."; exit 1; }
  gcloud compute instances stop "$VM" --zone "$ZONA" "${G[@]}"
  gcloud compute instances set-service-account "$VM" --zone "$ZONA" "${G[@]}" \
    --service-account="$SA_VM" --scopes=cloud-platform
  gcloud compute instances start "$VM" --zone "$ZONA" "${G[@]}"
}

# Grava os metadados e aplica na VM (que pode ter acabado de ligar)
aplicar_metadados() {
  gcloud compute instances add-metadata "$VM" --zone "$ZONA" "${G[@]}" --metadata="$(metadados)"
  echo "Esperando a VM aceitar SSH..."
  for _ in $(seq 1 20); do na_vm true 2>/dev/null && break; sleep 10; done
  na_vm "sudo bash $REMOTO/atualizar.sh"
}

# Fotos do Swell Go: bucket com leitura pública (o navegador baixa direto de storage.googleapis.com) e a conta de
# serviço da VM gravando só nele. A API pega o token pelo servidor de metadados: nenhuma chave na VM.
fotos() {
  [[ -n "$FOTOS_BUCKET" ]] || { echo "Defina FOTOS_BUCKET em vm/$AMBIENTE.env" >&2; exit 1; }
  gcloud services enable storage.googleapis.com "${G[@]}"

  passo "Bucket gs://$FOTOS_BUCKET ($REGIAO, Standard, leitura pública)"
  existe gcloud storage buckets describe "gs://$FOTOS_BUCKET" "${G[@]}" || \
    gcloud storage buckets create "gs://$FOTOS_BUCKET" --location="$REGIAO" --default-storage-class=STANDARD \
      --uniform-bucket-level-access "${G[@]}"
  gcloud storage buckets add-iam-policy-binding "gs://$FOTOS_BUCKET" "${G[@]}" >/dev/null \
    --member=allUsers --role=roles/storage.objectViewer

  conta_da_vm

  passo "Permissão da $SA_VM só no bucket (criar e apagar fotos)"
  gcloud storage buckets add-iam-policy-binding "gs://$FOTOS_BUCKET" "${G[@]}" >/dev/null \
    --member="serviceAccount:$SA_VM" --role=roles/storage.objectUser

  passo "Liga as fotos na swellgo-api"
  aplicar_metadados
  echo "Pronto: as fotos vão para gs://$FOTOS_BUCKET (https://storage.googleapis.com/$FOTOS_BUCKET/...)."
}

# Tradução dos cadastros do Swell Go (Google Cloud Translation, modelo NMT) com a conta de serviço da VM: nenhuma chave.
# Dois freios para ficar na cota gratuita: o limite mensal da API (TRADUCAO_LIMITE_MENSAL) e o diário do Google, que é
# "ilimitado" até ser trocado no console; por isso o comando pede para conferi-lo antes de ligar.
traducao() {
  [[ -n "$TRADUCAO_LIMITE_MENSAL" && -n "$TRADUCAO_LIMITE_DIARIO" ]] || {
    echo "Defina TRADUCAO_LIMITE_MENSAL e TRADUCAO_LIMITE_DIARIO em vm/$AMBIENTE.env" >&2; exit 1; }
  passo "Ativa a API de tradução em $PROJETO"
  gcloud services enable translate.googleapis.com "${G[@]}"

  passo "Limite diário no Google"
  echo "Abra https://console.cloud.google.com/apis/api/translate.googleapis.com/quotas?project=$PROJETO"
  echo "e troque a cota de caracteres por dia do modelo geral (\"ilimitado\" por padrão) para $TRADUCAO_LIMITE_DIARIO."
  read -r -p "O limite diário já está em $TRADUCAO_LIMITE_DIARIO? Digite sim: " CONFIRMA
  [[ "$CONFIRMA" == sim ]] || { echo "Cancelado: a tradução continua desligada na API. Rode de novo depois de ajustar."; exit 1; }

  conta_da_vm
  passo "Permissão da $SA_VM para traduzir"
  gcloud projects add-iam-policy-binding "$PROJETO" >/dev/null \
    --member="serviceAccount:$SA_VM" --role=roles/cloudtranslate.user --condition=None

  passo "Liga a tradução na swellgo-api (até $TRADUCAO_LIMITE_MENSAL caracteres por mês)"
  aplicar_metadados
  echo "Pronto: os cadastros começam a ser traduzidos em alguns minutos."
}

# Cloud SQL (PostgreSQL 16) no projeto e na região da VM, só com IP privado na rede "default" (acesso a serviços
# privados do Google por peering): a VM conecta direto, sem IP público nem proxy. Bancos e usuários: vm/bancos.sh.
cloudsql() {
  local faixa="google-servicos-privados"
  passo "Cloud SQL $CLOUDSQL_INSTANCIA ($CLOUDSQL_TIER, $REGIAO, IP privado, backup por $CLOUDSQL_BACKUP_DIAS dias)"
  gcloud services enable sqladmin.googleapis.com servicenetworking.googleapis.com "${G[@]}"
  existe gcloud compute addresses describe "$faixa" --global "${G[@]}" || \
    gcloud compute addresses create "$faixa" --global --purpose=VPC_PEERING --prefix-length=20 --network=default "${G[@]}"
  gcloud services vpc-peerings connect --service=servicenetworking.googleapis.com \
    --ranges="$faixa" --network=default "${G[@]}" 2>/dev/null || \
  gcloud services vpc-peerings update --service=servicenetworking.googleapis.com \
    --ranges="$faixa" --network=default --force "${G[@]}"
  if ! existe gcloud sql instances describe "$CLOUDSQL_INSTANCIA" "${G[@]}"; then
    # Backup às 5h30 UTC (2h30 em Brasília). A senha do usuário postgres é trocada pela do vm/.env no "instalar".
    gcloud sql instances create "$CLOUDSQL_INSTANCIA" "${G[@]}" \
      --database-version=POSTGRES_16 --edition=enterprise --tier="$CLOUDSQL_TIER" \
      --region="$REGIAO" --availability-type=zonal \
      --storage-type=SSD --storage-size=10 --storage-auto-increase \
      --network="projects/$PROJETO/global/networks/default" --no-assign-ip --ssl-mode=ENCRYPTED_ONLY \
      --backup-start-time=05:30 --retained-backups-count="$CLOUDSQL_BACKUP_DIAS" \
      --enable-point-in-time-recovery --retained-transaction-log-days=7 \
      --database-flags=max_connections=100 \
      --maintenance-window-day=SUN --maintenance-window-hour=7 \
      --deletion-protection --root-password="$(openssl rand -hex 24)"
  fi
  echo "IP privado do banco: $(ip_banco)"
}

# Bancos e usuários no Cloud SQL: a senha do usuário postgres passa a ser a PG_SENHA do vm/.env da VM e o
# vm/bancos.sh (na VM) cria o que falta com as senhas do mesmo .env. Seguro rodar de novo.
preparar_banco() {
  local pg
  passo "Bancos e usuários no Cloud SQL $CLOUDSQL_INSTANCIA"
  pg=$(na_vm "sudo grep '^PG_SENHA=' $REMOTO/.env | cut -d= -f2-")
  pg=${pg//$'\r'/}
  [[ -n "$pg" ]] || { echo "PG_SENHA não encontrada no vm/.env da VM." >&2; exit 1; }
  gcloud sql users set-password postgres --instance="$CLOUDSQL_INSTANCIA" --password="$pg" "${G[@]}"
  na_vm "sudo bash $REMOTO/bancos.sh"
}

dns() {
  local ip; ip=$(ip_fixo)
  if [[ -z "$DOMINIO" ]]; then
    echo "Sem DOMINIO em vm/$AMBIENTE.env: os endereços usam sslip.io (nada a fazer no DNS)."
    return
  fi
  echo "No painel de DNS do domínio $DOMINIO, crie estes registros (tipo A, TTL 3600):"
  # site da Flex na raiz do domínio do ambiente: "hml" na homologação, "@" (o próprio domínio) na produção
  printf '  %-28s A  %s\n' "${SUBDOMINIO:-@}" "$ip"
  # monitor (Grafana): nos dois ambientes; painel: só na homologação
  local nomes=(roots swell swellgo auth monitor)
  if [[ "$AMBIENTE" != producao ]]; then nomes+=(painel); fi
  for n in "${nomes[@]}"; do
    printf '  %-28s A  %s\n' "$n${SUBDOMINIO:+.$SUBDOMINIO}" "$ip"
  done
  # swellgo.<domínio>: hoje só redireciona para o domínio próprio do Swell Go (mantenha para links e QR Codes antigos)
  if [[ -n "${DOMINIO_SWELLGO:-}" ]]; then
    echo "No painel de DNS do domínio $DOMINIO_SWELLGO (Swell Go), crie (tipo A, TTL 3600):"
    printf '  %-28s A  %s\n' "${SUBDOMINIO:-@}" "$ip"
    [[ -z "$SUBDOMINIO" ]] && printf '  %-28s A  %s   (redireciona para %s)\n' www "$ip" "$DOMINIO_SWELLGO"
  fi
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
  # VM com conta de serviço (push ou fotos): o OS Login exige poder "agir como" ela para entrar
  local sa_vm
  for sa_vm in "$CONTA_PUSH" "$CONTA_FOTOS"; do
    if existe gcloud iam service-accounts describe "$(conta "$sa_vm")" "${G[@]}"; then
      gcloud iam service-accounts add-iam-policy-binding "$(conta "$sa_vm")" "${G[@]}" >/dev/null \
        --member="serviceAccount:$(conta "$CONTA_DEPLOY")" --role=roles/iam.serviceAccountUser
    fi
  done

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

    # Banco antes da VM: o IP privado dele vai nos metadados (solutions-db-host)
    if [[ -n "$CLOUDSQL_INSTANCIA" ]]; then cloudsql; fi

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
    if [[ -n "$CLOUDSQL_INSTANCIA" ]]; then
      preparar_banco
      na_vm "sudo bash $REMOTO/atualizar.sh"   # sobe de novo o que já tem imagem, agora com os bancos prontos
    fi
    ;;

  atualizar)
    na_vm "sudo bash $REMOTO/atualizar.sh $*"
    ;;

  voltar)
    [[ $# -eq 2 ]] || { echo "Uso: bash vm/vm.sh $AMBIENTE voltar <serviço> <versão>   (versões: bash vm/vm.sh $AMBIENTE status)" >&2; exit 1; }
    na_vm "sudo docker tag solutions/$1:$2 solutions/$1:latest && sudo bash $REMOTO/atualizar.sh $1"
    ;;

  asaas)
    na_vm -t "sudo bash $REMOTO/asaas.sh"
    ;;

  fotos)
    fotos
    ;;

  traducao)
    traducao
    ;;

  aprovar-subconta)
    [[ "$AMBIENTE" != producao ]] || { echo "Só no sandbox (homologação): na produção quem aprova é o Asaas." >&2; exit 1; }
    [[ "${1:-}" =~ ^[0-9]+$ ]] || { echo "Informe o id da empresa do Swell Go, ex.: bash vm/vm.sh $AMBIENTE aprovar-subconta 1" >&2; exit 1; }
    na_vm "sudo bash $REMOTO/aprovar-subconta.sh $1"
    ;;

  backup)
    if [[ -n "$CLOUDSQL_INSTANCIA" ]]; then
      gcloud sql backups create --instance="$CLOUDSQL_INSTANCIA" --description="manual (vm.sh backup)" "${G[@]}"
      gcloud sql backups list --instance="$CLOUDSQL_INSTANCIA" --limit=5 "${G[@]}"
    else
      na_vm "sudo bash $REMOTO/backup.sh"
    fi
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
    if [[ -n "$CLOUDSQL_INSTANCIA" ]]; then
      echo "Cloud SQL $CLOUDSQL_INSTANCIA: $(gcloud sql instances describe "$CLOUDSQL_INSTANCIA" "${G[@]}" \
        --format='value(state,settings.tier)' 2>/dev/null || echo 'não encontrado') ($(ip_banco))"
    fi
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
    if [[ -n "$CLOUDSQL_INSTANCIA" ]]; then
      echo "O Cloud SQL $CLOUDSQL_INSTANCIA (com os dados) também fica: tem proteção contra exclusão e continua cobrando."
    fi
    ;;

  *)
    uso
    ;;
esac
