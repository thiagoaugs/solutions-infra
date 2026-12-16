#!/usr/bin/env bash
# Publica um serviço numa VM. Roda no GitHub Actions (já autenticado no GCP com a conta de deploy do ambiente), nunca
# na VM: constrói a imagem no runner, envia por SSH (docker save | docker load, OS Login) e sobe o contêiner
# (vm/atualizar.sh). A e2-micro da homologação não tem memória para Maven/Angular, por isso nada é construído lá.
# Uso: bash solutions-infra/vm/publicar.sh <ambiente> <serviço> <contexto> [dockerfile]
#   bash solutions-infra/vm/publicar.sh homologacao roots-api .
#   bash solutions-infra/vm/publicar.sh producao roots-front . solutions-infra/vm/front.Dockerfile
#   bash vm/publicar.sh homologacao keycloak keycloak vm/keycloak.Dockerfile          (no próprio solutions-infra)
# VERSAO (opcional, ex.: v1.2.3): a imagem também fica com esse nome na VM, para voltar (vm.sh <ambiente> voltar).
set -euo pipefail
VMDIR="$(cd "$(dirname "$0")" && pwd)"
AMB="${1:?informe o ambiente (homologacao|producao)}"
[[ -f "$VMDIR/$AMB.env" ]] || { echo "Ambiente desconhecido: $AMB" >&2; exit 2; }
# shellcheck source=homologacao.env
source "$VMDIR/$AMB.env"
SERVICO="${2:?informe o serviço}"; CONTEXTO="${3:?informe a pasta do build}"; DOCKERFILE="${4:-}"
case "$SERVICO" in
  keycloak|roots-api|roots-front|swell-api|swell-front|swellgo-api|swellgo-front|pagamentos-api|flex-site) ;;
  *) echo "Serviço desconhecido: $SERVICO" >&2; exit 2 ;;
esac
IMAGEM="solutions/$SERVICO"
G=(--project "$PROJETO")
# chave de host nova a cada runner: aceitar sem perguntar (o acesso em si é controlado pelo IAM/OS Login)
SSH=(gcloud compute ssh "$VM" --zone "$ZONA" "${G[@]}" --quiet --strict-host-key-checking=no
     --ssh-flag=-oServerAliveInterval=30)

ESTADO=$(gcloud compute instances describe "$VM" --zone "$ZONA" "${G[@]}" --format='value(status)')
if [[ "$ESTADO" != RUNNING ]]; then
  echo "::error::A VM $VM está $ESTADO. Ligue com 'bash vm/vm.sh $AMB ligar' e rode o workflow de novo." >&2
  exit 1
fi

TAGS=("$IMAGEM:latest")
[[ -n "${VERSAO:-}" ]] && TAGS+=("$IMAGEM:$VERSAO")
echo "==> build ${TAGS[*]} ($AMB)"
ARGS=()
for t in "${TAGS[@]}"; do ARGS+=(-t "$t"); done
[[ -n "$DOCKERFILE" ]] && ARGS+=(-f "$DOCKERFILE")
docker build "${ARGS[@]}" "$CONTEXTO"

echo "==> envio para a VM $VM ($(docker image inspect "$IMAGEM:latest" --format '{{.Size}}' | numfmt --to=iec) sem compressão)"
docker save "${TAGS[@]}" | gzip -1 | "${SSH[@]}" --command 'gunzip | sudo docker load'

echo "==> subida de $SERVICO"
"${SSH[@]}" --command "sudo bash /opt/solutions/solutions-infra/vm/atualizar.sh $SERVICO"
