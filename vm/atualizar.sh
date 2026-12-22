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

# Configuração do Caddy: o Caddyfile e os endereços ativos deste ambiente (caddy-ativos/, ver o painel abaixo).
# Guardada antes do git pull (ou herdada da 1ª execução, quando este script se reinicia abaixo).
estado_caddy() { { cat Caddyfile; cat caddy-ativos/*.caddy 2>/dev/null || true; } | sha256sum; }
CADDY_ANTES=${CADDY_ANTES_HERDADO:-$(estado_caddy)}
# Idem o monitoramento (regras, painéis e o que o vm/monitoramento.sh gera): mudou = reinicia os contêineres dele
# (|| true: na 1ª vez as pastas ainda não existem, e o find falhando derrubaria o script pelo pipefail)
estado_monitor() { { find monitoramento monitoramento-gerado -type f -exec sha256sum {} + 2>/dev/null || true; } | sort | sha256sum; }
MONITOR_ANTES=${MONITOR_ANTES_HERDADO:-$(estado_monitor)}
SCRIPT_ANTES=$(sha256sum "$VMDIR/atualizar.sh")

# Configuração (este repositório): homologação segue a main; produção, a última tag v* (só o que foi liberado)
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
# O bash continua rodando a versão deste script que já tinha carregado: se o git pull trouxe uma nova, roda a nova
# (senão uma mudança no compose.yml ou no Caddyfile que dependa dela só funcionaria na publicação seguinte).
if [[ -z "${ATUALIZAR_REINICIADO:-}" && "$(sha256sum "$VMDIR/atualizar.sh")" != "$SCRIPT_ANTES" ]]; then
  echo "==> atualizar.sh mudou: rodando a versão nova"
  exec env ATUALIZAR_REINICIADO=1 CADDY_ANTES_HERDADO="$CADDY_ANTES" MONITOR_ANTES_HERDADO="$MONITOR_ANTES" bash "$VMDIR/atualizar.sh" "$@"
fi
# Sem domínio: <ip-com-traços>.sslip.io (DNS público e gratuito que devolve o próprio IP)
SSLIP="$(meta network-interfaces/0/access-configs/0/external-ip | tr . -).sslip.io"
HOST_ROOTS=$(meta attributes/solutions-host-roots); HOST_ROOTS=${HOST_ROOTS:-roots.$SSLIP}
HOST_SWELL=$(meta attributes/solutions-host-swell); HOST_SWELL=${HOST_SWELL:-swell.$SSLIP}
HOST_SWELLGO=$(meta attributes/solutions-host-swellgo); HOST_SWELLGO=${HOST_SWELLGO:-swellgo.$SSLIP}
# endereços antigos do Swell Go (ex.: swellgo.flexsolutionsit.com.br, www.swellgo.com.br), separados por espaço:
# redirecionam para o HOST_SWELLGO (caddy-ativos/swellgo-antigos.caddy, abaixo)
HOSTS_SWELLGO_ANTIGOS=$(meta attributes/solutions-hosts-swellgo-antigos)
HOST_AUTH=$(meta attributes/solutions-host-auth);   HOST_AUTH=${HOST_AUTH:-auth.$SSLIP}
# Site da Flex: a raiz do domínio do ambiente (roots.hml.DOMINIO → hml.DOMINIO; sem domínio, <ip>.sslip.io)
HOST_FLEX=${HOST_ROOTS#roots.}
HOST_PAINEL="painel.$HOST_FLEX"
HOST_MONITOR="monitor.$HOST_FLEX"   # Grafana (vm/compose.monitoramento.yml, vm/monitor.caddy), com MONITORAMENTO=sim
FIREBASE=$(meta attributes/solutions-firebase)
definir AMBIENTE "$AMBIENTE"
definir HOST_ROOTS "$HOST_ROOTS"
definir HOST_SWELL "$HOST_SWELL"
definir HOST_SWELLGO "$HOST_SWELLGO"
definir HOST_AUTH "$HOST_AUTH"
definir HOST_FLEX "$HOST_FLEX"
definir HOST_PAINEL "$HOST_PAINEL"
definir HOST_MONITOR "$HOST_MONITOR"
definir FIREBASE_PROJETO "$FIREBASE"
# bucket das fotos do Swell Go (gravado pelo vm.sh fotos depois de criar o bucket e a permissão); vazio = desligado
definir SWELLGO_FOTOS_BUCKET "$(meta attributes/solutions-fotos-bucket)"
# tradução dos cadastros do Swell Go (gravado pelo vm.sh traducao); vazio = desligada
definir SWELLGO_TRADUCAO_PROJETO "$(meta attributes/solutions-traducao-projeto)"
definir SWELLGO_TRADUCAO_LIMITE_MENSAL "$(meta attributes/solutions-traducao-limite)"
definir PUSH_HABILITADO "$([[ -n "$FIREBASE" ]] && echo true || echo false)"
# Banco: Cloud SQL (IP privado nos metadados, gravado pelo vm.sh criar) ou PostgreSQL num contêiner da VM
DB_EXTERNO=$(meta attributes/solutions-db-host)
if [[ -n "$DB_EXTERNO" ]]; then
  definir DB_HOST "$DB_EXTERNO"
  definir DB_PARAMS "?sslmode=require"
  definir PG_SSLMODE require
  ARQUIVOS=compose.yml
else
  definir DB_HOST postgres
  definir DB_PARAMS ""
  definir PG_SSLMODE disable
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
# Pagamentos (pagamentos-api): segredos gerados uma vez, aqui e não só no instalar.sh, porque o compose.yml exige
# esses valores (${...:?}) em qualquer comando: uma VM que já existia passa a tê-los na primeira atualização.
# NUNCA regerar a PAGAMENTOS_CHAVE_CIFRA: ela decifra as chaves das subcontas gravadas no banco.
for chave in PAGAMENTOS_OWNER_SENHA PAGAMENTOS_APP_SENHA PAGAMENTOS_HMAC_SWELL PAGAMENTOS_HMAC_ROOTS \
             PAGAMENTOS_HMAC_SWELLGO ASAAS_WEBHOOK_TOKEN; do
  grep -q "^$chave=." "$ENV" || { definir "$chave" "$(openssl rand -hex 24)"; echo "==> $chave gerada em $ENV"; }
done
grep -q '^PAGAMENTOS_CHAVE_CIFRA=.' "$ENV" \
  || { definir PAGAMENTOS_CHAVE_CIFRA "$(openssl rand -base64 32)"; echo "==> PAGAMENTOS_CHAVE_CIFRA gerada em $ENV"; }
# Asaas: sandbox fora da produção. Chave e carteira da plataforma: bash vm/vm.sh <ambiente> asaas (vm/asaas.sh).
# Pagador estrangeiro: o sandbox aceita; na produção fica como estiver no .env (padrão false no compose.yml), ligar à
# mão só depois que o Asaas habilitar o recurso na conta.
if [[ "$AMBIENTE" == producao ]]; then
  definir ASAAS_URL https://api.asaas.com/v3
else
  definir ASAAS_URL https://api-sandbox.asaas.com/v3
  definir ASAAS_PAGADOR_ESTRANGEIRO true
fi
grep -q '^ASAAS_API_KEY=.' "$ENV" \
  || echo "    (pagamentos-api sem a chave do Asaas: rode no Cloud Shell  bash vm/vm.sh $AMBIENTE asaas)"
# Monitoramento (Prometheus, Alertmanager, Grafana e coletores, compose.monitoramento.yml): na produção sempre; na
# homologação só com 4 GB ou mais (e2-medium). Na e2-small (2 GB) não cabia junto das apps: as JVMs iam para a troca
# e a roots-api congelava minutos a cada GC (dez/2026: Hikari "Thread starvation", Broken pipe). A conta é pela
# memória real da VM, não pelo homologacao.env: se esta configuração chegar antes da troca de máquina, nada muda.
# Logs no Grafana (Loki + Alloy, compose.logs.yml): só na produção; na homologação os logs ficam no painel (Dozzle)
# e no vm.sh homologacao logs. O vm/monitoramento.sh lê o LOGS do .env.
MEMORIA_MB=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
MONITORAMENTO=nao
if [[ "$AMBIENTE" == producao ]] || (( MEMORIA_MB >= 3500 )); then MONITORAMENTO=sim; fi
[[ "$MONITORAMENTO" == nao ]] && echo "    (monitoramento desligado: a VM tem ${MEMORIA_MB} MB; liga com 4 GB, e2-medium)"
LOGS=nao; [[ "$AMBIENTE" == producao ]] && LOGS=sim
definir MONITORAMENTO "$MONITORAMENTO"
definir LOGS "$LOGS"
[[ "$MONITORAMENTO" == sim ]] && ARQUIVOS+=:compose.monitoramento.yml
[[ "$LOGS" == sim ]] && ARQUIVOS+=:compose.logs.yml
definir COMPOSE_FILE "$ARQUIVOS"

# ------------------------------------------------ subida
# Serviços das apps só sobem se a imagem já foi publicada (senão o compose tentaria baixá-la e falharia)
APPS=(keycloak roots-api roots-front swell-api swell-front swellgo-api swellgo-front pagamentos-api flex-site)
PEDIDOS=("$@")
[[ ${#PEDIDOS[@]} -gt 0 ]] || PEDIDOS=("${APPS[@]}")
SUBIR=(caddy)
[[ -n "$DB_EXTERNO" ]] || SUBIR+=(postgres)

# Painel (Dozzle), SÓ FORA DA PRODUÇÃO: na produção não sobe e o endereço dele nem entra no Caddy (os logs de lá têm
# dados de clientes; para ver, vm.sh producao logs/ssh). Login: usuário admin, senha PAINEL_SENHA do .env (gerada uma
# vez). Trocar a senha: apague painel/users.yml e a linha PAINEL_SENHA do .env e rode este script de novo. Sem o
# arquivo de login o painel não sobe (nunca aberto sem senha); uma falha aqui só avisa, não impede as apps.
mkdir -p caddy-ativos
PAINEL=sim; [[ "$AMBIENTE" == producao ]] && PAINEL=nao
if [[ "$PAINEL" == nao ]]; then
  rm -f caddy-ativos/painel.caddy
  docker compose rm -sf painel >/dev/null 2>&1 || true
fi
[[ "$PAINEL" == sim ]] && mkdir -p painel && chmod 700 painel
if [[ "$PAINEL" == sim && ! -s painel/users.yml ]]; then
  PAINEL_SENHA=$(grep '^PAINEL_SENHA=' "$ENV" | cut -d= -f2- || true)
  if [[ -z "$PAINEL_SENHA" ]]; then PAINEL_SENHA=$(openssl rand -hex 12); definir PAINEL_SENHA "$PAINEL_SENHA"; fi
  IMAGEM_PAINEL=$(sed -n 's|^ *image: *\(amir20/dozzle:[^ ]*\).*|\1|p' compose.yml)
  if docker run --rm "$IMAGEM_PAINEL" generate admin --name "Admin $AMBIENTE" --password "$PAINEL_SENHA" \
       > painel/users.yml.tmp && grep -q '^ *admin:' painel/users.yml.tmp; then
    mv painel/users.yml.tmp painel/users.yml && chmod 600 painel/users.yml
    echo "==> login do painel criado: usuário admin, senha em PAINEL_SENHA (sudo grep PAINEL_SENHA $ENV)"
  else
    rm -f painel/users.yml.tmp
    echo "    (aviso: não foi possível criar o login do painel; ele fica desligado até a próxima atualização)" >&2
  fi
fi
if [[ "$PAINEL" == sim && -s painel/users.yml ]]; then
  SUBIR+=(painel)
  cp painel.caddy caddy-ativos/painel.caddy
fi
MONITOR=(prometheus alertmanager grafana node-exporter cadvisor blackbox postgres-exporter)
RELER=(prometheus alertmanager blackbox grafana)   # releem a configuração ao reiniciar
if [[ "$MONITORAMENTO" == sim ]]; then
  # senha do Grafana (gerada uma vez; usuário admin), alvos e canal dos alertas (vm/monitoramento.sh)
  if ! grep -q '^GRAFANA_SENHA=.' "$ENV"; then definir GRAFANA_SENHA "$(openssl rand -hex 12)"; fi
  bash "$VMDIR/monitoramento.sh"
  cp monitor.caddy caddy-ativos/monitor.caddy
else
  # sem monitoramento: para e remove os contêineres dele, se vieram de antes, e tira o Grafana do Caddy (os volumes
  # ficam; apagar à mão: docker volume rm solutions_prometheus-dados solutions_alertmanager-dados solutions_grafana-dados)
  rm -f caddy-ativos/monitor.caddy
  COMPOSE_FILE="$ARQUIVOS:compose.monitoramento.yml:compose.logs.yml" \
    docker compose rm -sf "${MONITOR[@]}" >/dev/null 2>&1 || true
  MONITOR=(); RELER=()
fi
if [[ "$LOGS" == sim ]]; then
  MONITOR+=(loki alloy); RELER+=(loki alloy)
else
  # sem logs: para e remove Loki e Alloy, se vieram de antes (os volumes com os logs ficam; apagar à mão:
  # docker volume rm solutions_loki-dados solutions_alloy-dados)
  COMPOSE_FILE="$ARQUIVOS:compose.monitoramento.yml:compose.logs.yml" docker compose rm -sf loki alloy >/dev/null 2>&1 || true
fi
SUBIR+=("${MONITOR[@]}")
# Endereços antigos do Swell Go → HOST_SWELLGO, com o mesmo caminho (links e QR Codes já impressos continuam valendo)
if [[ -n "${HOSTS_SWELLGO_ANTIGOS// /}" ]]; then
  # shellcheck disable=SC2016  # {$HOST_SWELLGO} é do Caddy
  printf '%s {\n\tredir https://{$HOST_SWELLGO}{uri} 308\n}\n' "$(echo $HOSTS_SWELLGO_ANTIGOS | sed 's/ /, /g')" \
    > caddy-ativos/swellgo-antigos.caddy
else
  rm -f caddy-ativos/swellgo-antigos.caddy
fi
for s in "${PEDIDOS[@]}"; do
  if docker image inspect "solutions/$s:latest" >/dev/null 2>&1; then SUBIR+=("$s")
  else echo "    (sem imagem solutions/$s ainda: publique pelo GitHub Actions)"; fi
done

# PostgreSQL no contêiner (homologação): o postgres-init só roda na 1ª criação do volume. Bancos e usuários de apps
# que chegaram depois (ex.: pagamentos) são criados aqui, antes das apps subirem. Seguro rodar sempre: só cria o
# que falta. (Produção/Cloud SQL: vm/bancos.sh, pelo "vm.sh producao instalar".)
if [[ -z "$DB_EXTERNO" ]]; then
  docker compose up -d --no-build postgres
  for _ in $(seq 1 30); do docker compose exec -T postgres pg_isready -U postgres >/dev/null 2>&1 && break; sleep 2; done
  docker compose exec -T postgres sh /docker-entrypoint-initdb.d/01-bancos.sh >/dev/null
fi

echo "==> subida ($AMBIENTE): ${SUBIR[*]}"
docker compose up -d --no-build "${SUBIR[@]}"
# O Caddyfile é montado como arquivo: o git pull troca o arquivo e o contêiner continuaria vendo o antigo
if [[ "$(estado_caddy)" != "$CADDY_ANTES" ]]; then
  echo "==> configuração do Caddy mudou: recriando o caddy"
  docker compose up -d --no-build --force-recreate caddy
fi
# Pastas montadas: os contêineres já veem os arquivos novos, mas só os releem ao reiniciar
# (RELER vazio = sem monitoramento: um "docker compose restart" sem serviços reiniciaria tudo)
if [[ ${#RELER[@]} -gt 0 && "$(estado_monitor)" != "$MONITOR_ANTES" ]]; then
  echo "==> configuração do monitoramento mudou: reiniciando ${RELER[*]}"
  docker compose restart "${RELER[@]}"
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
echo "Swell Go: https://$HOST_SWELLGO/landing/   (app em /app/, portal Itacaré em /itacare/)"
echo "Keycloak: https://$HOST_AUTH   (realms roots, praia e swellgo)"
echo "Flex:     https://$HOST_FLEX   (webhook do Asaas em /api/webhooks/asaas)"
if [[ "$MONITORAMENTO" == sim ]]; then echo "Grafana:  https://$HOST_MONITOR   (métricas e alertas; usuário admin, senha GRAFANA_SENHA do .env)"; fi
if [[ "$PAINEL" == sim ]]; then echo "Painel:   https://$HOST_PAINEL   (contêineres e logs; usuário admin, senha PAINEL_SENHA do .env)"; fi
echo "Keycloak e APIs levam alguns minutos para ficar prontos depois de reiniciar."
