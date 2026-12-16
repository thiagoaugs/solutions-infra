#!/usr/bin/env bash
# PRODUÇÃO (Cloud SQL): cria bancos e usuários das apps com as senhas do vm/.env, rodando o mesmo
# postgres-init/01-bancos.sh da homologação num contêiner avulso conectado ao Cloud SQL. Seguro rodar de novo.
# Chamado pelo "vm.sh producao instalar", depois de acertar a senha do usuário postgres do Cloud SQL (= PG_SENHA).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"
ENV="$VMDIR/.env"
[[ -f "$ENV" ]] || { echo "Falta $ENV: rode primeiro vm/instalar.sh" >&2; exit 1; }
valor() { grep "^$1=" "$ENV" | tail -n 1 | cut -d= -f2-; }

PGHOST=$(valor DB_HOST)
if [[ -z "$PGHOST" || "$PGHOST" == postgres ]]; then
  echo "Esta VM não usa Cloud SQL (DB_HOST=${PGHOST:-vazio}): os bancos nascem com o contêiner do PostgreSQL." >&2
  exit 1
fi
# Senhas só por variáveis de ambiente exportadas (não aparecem na linha de comando do docker)
export PGHOST PGPASSWORD PGSSLMODE=require POSTGRES_USER=postgres ROOTS_OWNER_SENHA SWELL_OWNER_SENHA SWELLGO_OWNER_SENHA PAGAMENTOS_OWNER_SENHA KC_DB_SENHA
PGPASSWORD=$(valor PG_SENHA)
ROOTS_OWNER_SENHA=$(valor ROOTS_OWNER_SENHA)
SWELL_OWNER_SENHA=$(valor SWELL_OWNER_SENHA)
SWELLGO_OWNER_SENHA=$(valor SWELLGO_OWNER_SENHA)
PAGAMENTOS_OWNER_SENHA=$(valor PAGAMENTOS_OWNER_SENHA)
KC_DB_SENHA=$(valor KC_DB_SENHA)

echo "==> bancos e usuários em $PGHOST"
docker run --rm -e PGHOST -e PGPASSWORD -e PGSSLMODE -e POSTGRES_USER \
  -e ROOTS_OWNER_SENHA -e SWELL_OWNER_SENHA -e SWELLGO_OWNER_SENHA -e PAGAMENTOS_OWNER_SENHA -e KC_DB_SENHA \
  -v "$VMDIR/postgres-init:/init:ro" postgres:16-alpine sh /init/01-bancos.sh
echo "Pronto: bancos roots, praia, swellgo, pagamentos e keycloak."
