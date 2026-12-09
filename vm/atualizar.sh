#!/usr/bin/env bash
# Aplica a configuração e as imagens que já estão NA VM (não constrói nada: as imagens chegam pelo vm/publicar.sh, no
# GitHub Actions). Faz git pull do solutions-infra, acerta ambiente e endereços e sobe os contêineres.
# Uso (na VM, como root):  bash vm/atualizar.sh [serviço ...]   ex.: bash vm/atualizar.sh roots-api
# Sem serviços, sobe tudo o que já tem imagem. Só reinicia os contêineres cuja imagem ou configuração mudou.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"
ENV="$VMDIR/.env"
[[ -f "$ENV" ]] || { echo "Falta $ENV: rode primeiro vm/instalar.sh (bash vm/vm.sh <ambiente> instalar)" >&2; exit 1; }
cd "$VMDIR"
# uma atualização por vez (dois repositórios podem publicar ao mesmo tempo)
exec 9>/run/solutions-atualizar.lock
flock 9

meta() { curl -fs -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/$1" || true; }
definir() {   # CHAVE VALOR: troca a linha no .env (ou acrescenta)
  if grep -q "^$1=" "$ENV"; then sed -i "s|^$1=.*|$1=$2|" "$ENV"; else echo "$1=$2" >> "$ENV"; fi
}
AMBIENTE=$(meta attributes/solutions-ambiente); AMBIENTE=${AMBIENTE:-homologacao}

# Configuração (este repositório): homologação segue a main; produção, a última tag v* (só o que foi liberado)
CADDY_ANTES=$(sha256sum Caddyfile)
if [[ -d ../.git ]]; then
  git -C .. fetch -q --tags origin
  VERSAO_INFRA=""
  [[ "$AMBIENTE" == producao ]] && VERSAO_INFRA=$(git -C .. tag -l 'v*' --sort=-v:refname | head -n 1)
  if [[ -n "$VERSAO_INFRA" ]]; then
    echo "==> solutions-infra $VERSAO_INFRA"
    git -C .. checkout -q "$VERSAO_INFRA"
  else
    echo "==> solutions-infra main"
    git -C .. checkout -q main && git -C .. merge -q --ff-only origin/main
  fi
fi
# Sem domínio: <ip-com-traços>.sslip.io (DNS público e gratuito que devolve o próprio IP)
SSLIP="$(meta network-interfaces/0/access-configs/0/external-ip | tr . -).sslip.io"
HOST_ROOTS=$(meta attributes/solutions-host-roots); HOST_ROOTS=${HOST_ROOTS:-roots.$SSLIP}
HOST_SWELL=$(meta attributes/solutions-host-swell); HOST_SWELL=${HOST_SWELL:-swell.$SSLIP}
HOST_AUTH=$(meta attributes/solutions-host-auth);   HOST_AUTH=${HOST_AUTH:-auth.$SSLIP}
# Site da Flex: a raiz do domínio do ambiente (roots.hml.DOMINIO → hml.DOMINIO; sem domínio, <ip>.sslip.io)
HOST_FLEX=${HOST_ROOTS#roots.}
FIREBASE=$(meta attributes/solutions-firebase)
definir AMBIENTE "$AMBIENTE"
definir HOST_ROOTS "$HOST_ROOTS"
definir HOST_SWELL "$HOST_SWELL"
definir HOST_AUTH "$HOST_AUTH"
definir HOST_FLEX "$HOST_FLEX"
definir FIREBASE_PROJETO "$FIREBASE"
definir PUSH_HABILITADO "$([[ -n "$FIREBASE" ]] && echo true || echo false)"
# Banco: Cloud SQL (IP privado nos metadados, gravado pelo vm.sh criar) ou PostgreSQL num contêiner da VM
DB_EXTERNO=$(meta attributes/solutions-db-host)
if [[ -n "$DB_EXTERNO" ]]; then
  definir DB_HOST "$DB_EXTERNO"
  definir DB_PARAMS "?sslmode=require"
  ARQUIVOS=compose.yml
else
  definir DB_HOST postgres
  definir DB_PARAMS ""
  ARQUIVOS=compose.yml:compose.postgres.yml
fi
if [[ "$AMBIENTE" == producao ]]; then
  [[ -n "$DB_EXTERNO" ]] || { echo "Produção sem Cloud SQL nos metadados (solutions-db-host): rode no Cloud Shell
  bash vm/vm.sh producao criar   (cria o Cloud SQL e grava o IP dele na VM) e depois  bash vm/vm.sh producao instalar" >&2; exit 1; }
  definir DADOS_EXEMPLO false
  ARQUIVOS+=:compose.producao.yml
else
  definir DADOS_EXEMPLO true
fi
definir COMPOSE_FILE "$ARQUIVOS"

# ------------------------------------------------ subida
# Serviços das apps só sobem se a imagem já foi publicada (senão o compose tentaria baixá-la e falharia)
APPS=(keycloak roots-api roots-front swell-api swell-front flex-site)
PEDIDOS=("$@")
[[ ${#PEDIDOS[@]} -gt 0 ]] || PEDIDOS=("${APPS[@]}")
SUBIR=(caddy)
[[ -n "$DB_EXTERNO" ]] || SUBIR+=(postgres)
for s in "${PEDIDOS[@]}"; do
  if docker image inspect "solutions/$s:latest" >/dev/null 2>&1; then SUBIR+=("$s")
  else echo "    (sem imagem solutions/$s ainda: publique pelo GitHub Actions)"; fi
done

echo "==> subida ($AMBIENTE): ${SUBIR[*]}"
docker compose up -d --no-build "${SUBIR[@]}"
# O Caddyfile é montado como arquivo: o git pull troca o arquivo e o contêiner continuaria vendo o antigo
if [[ "$(sha256sum Caddyfile)" != "$CADDY_ANTES" ]]; then
  echo "==> Caddyfile mudou: recriando o caddy"
  docker compose up -d --no-build --force-recreate caddy
fi

# Versões (tags v1.2.3, na produção): guarda as 3 mais novas de cada app para voltar (vm.sh <ambiente> voltar)
for s in "${APPS[@]}"; do
  docker image ls "solutions/$s" --format '{{.Tag}}' | { grep '^v' || true; } | sort -V | head -n -3 \
    | while read -r v; do docker image rm "solutions/$s:$v" >/dev/null; done
done
docker image prune -f >/dev/null

echo
docker compose ps --format 'table {{.Service}}\t{{.Image}}\t{{.Status}}'
echo
echo "Roots:    https://$HOST_ROOTS"
echo "Swell:    https://$HOST_SWELL"
echo "Keycloak: https://$HOST_AUTH   (realms roots e praia)"
echo "Keycloak e APIs levam alguns minutos para ficar prontos depois de reiniciar."
