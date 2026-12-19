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
     --ssh-flag=-oServerAliveInterval=30 --ssh-flag=-oConnectTimeout=20)
# O SSH pode falhar por um instante (chave nova do runner ainda chegando ao OS Login, VM ocupada, queda no envio):
# tenta de novo antes de desistir. Só para o que pode ser repetido sem efeito colateral.
TENTATIVAS=4
PAUSA="${PUBLICAR_PAUSA:-15}"   # segundos; dobra a cada falha (15, 30, 60)
repetir() {   # DESCRIÇÃO COMANDO [ARGUMENTOS...]
  local oque="$1" n=1 espera="$PAUSA"; shift
  until "$@"; do
    if (( n >= TENTATIVAS )); then
      echo "::error::$oque falhou $TENTATIVAS vezes na VM $VM. O motivo está nas linhas acima." >&2
      return 1
    fi
    echo "::warning::$oque falhou (tentativa $n de $TENTATIVAS). Nova tentativa em ${espera}s." >&2
    sleep "$espera"
    n=$((n + 1)); espera=$((espera * 2))
  done
}
conectar() { "${SSH[@]}" --command true; }
enviar() { docker save "${TAGS[@]}" | gzip -1 | "${SSH[@]}" --command 'gunzip | sudo docker load'; }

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
repetir "Conexão SSH" conectar
repetir "Envio da imagem" enviar

# A subida roda uma vez só (repetir no meio dela poderia reiniciar o serviço de novo): antes, garante a conexão
echo "==> subida de $SERVICO"
repetir "Conexão SSH" conectar
"${SSH[@]}" --command "sudo bash /opt/solutions/solutions-infra/vm/atualizar.sh $SERVICO"
