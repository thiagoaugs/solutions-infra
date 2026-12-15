#!/usr/bin/env bash
# Preparação NA VM (uma vez; seguro rodar de novo). Chamado pelo "bash vm/vm.sh <ambiente> instalar".
#   1. pede o e-mail do administrador e gera vm/.env com senhas aleatórias (fica só na VM, nunca no git);
#   2. sobe o que já existe (Caddy, e o Postgres na homologação; as apps sobem quando o GitHub Actions publicar as
#      imagens delas). Na produção (Cloud SQL), o vm.sh cria bancos e usuários em seguida (vm/bancos.sh).
# Nenhum código das apps vem para a VM: as imagens chegam prontas (vm/publicar.sh), então não há token do GitHub aqui.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"

# ---------------------------------------------------------------- vm/.env (senhas)
ENV="$VMDIR/.env"
if [[ ! -f "$ENV" ]]; then
  read -r -p "E-mail do administrador inicial das apps (login master/admin): " ADMIN_EMAIL
  [[ "$ADMIN_EMAIL" == *@* ]] || { echo "E-mail inválido." >&2; exit 1; }
  senha() { openssl rand -hex 24; }
  # Web Push (VAPID) do Swell: P-256 em base64url (pública = ponto de 65 bytes; privada = d de 32 bytes)
  b64url() { base64 | tr -d '=\n' | tr '/+' '_-'; }
  PEM="$(mktemp)"
  openssl ecparam -name prime256v1 -genkey -noout -out "$PEM"
  VAPID_PRIV="$(openssl ec -in "$PEM" -outform DER 2>/dev/null | tail -c +8 | head -c 32 | b64url)"
  VAPID_PUB="$(openssl ec -in "$PEM" -pubout -outform DER 2>/dev/null | tail -c 65 | b64url)"
  rm -f "$PEM"
  umask 077
  cat > "$ENV" <<EOF
# Gerado por vm/instalar.sh em $(date -u +%Y-%m-%dT%H:%MZ). Só existe nesta VM. Apagar = perder o acesso aos bancos.
# Ambiente, endereços e push: o atualizar.sh reescreve a cada execução (metadados da VM).
ADMIN_EMAIL=$ADMIN_EMAIL
PG_SENHA=$(senha)
KC_DB_SENHA=$(senha)
KC_ADMIN_SENHA=$(senha)
ROOTS_OWNER_SENHA=$(senha)
ROOTS_APP_SENHA=$(senha)
ROOTS_KC_API_SECRET=$(senha)
ROOTS_ADMIN_SENHA_INICIAL=$(openssl rand -hex 8)
SWELL_OWNER_SENHA=$(senha)
SWELL_APP_SENHA=$(senha)
SWELL_KC_API_SECRET=$(senha)
SWELL_ADMIN_SENHA_INICIAL=$(openssl rand -hex 8)
SWELLGO_OWNER_SENHA=$(senha)
SWELLGO_APP_SENHA=$(senha)
SWELLGO_KC_API_SECRET=$(senha)
SWELLGO_ADMIN_SENHA_INICIAL=$(openssl rand -hex 8)
WEBPUSH_CHAVE_PUBLICA=$VAPID_PUB
WEBPUSH_CHAVE_PRIVADA=$VAPID_PRIV
EOF
  echo "==> senhas geradas em $ENV"
fi
# Apps que chegaram depois da 1ª instalação (ex.: Swell Go): acrescenta só as senhas que faltam no .env que já existe
for chave in SWELLGO_OWNER_SENHA SWELLGO_APP_SENHA SWELLGO_KC_API_SECRET; do
  grep -q "^$chave=" "$ENV" || { echo "$chave=$(openssl rand -hex 24)" >> "$ENV"; echo "==> $chave acrescentada em $ENV"; }
done
grep -q "^SWELLGO_ADMIN_SENHA_INICIAL=" "$ENV" || echo "SWELLGO_ADMIN_SENHA_INICIAL=$(openssl rand -hex 8)" >> "$ENV"

bash "$VMDIR/atualizar.sh"

# Homologação (PostgreSQL no contêiner): o postgres-init só roda na 1ª criação do volume. Numa VM que já existia,
# cria agora os bancos e usuários de apps novas (ex.: swellgo). Seguro rodar de novo: só cria o que falta.
# (Produção/Cloud SQL: o vm.sh roda o vm/bancos.sh logo depois deste script.)
if [[ "$(grep '^DB_HOST=' "$ENV" | cut -d= -f2-)" == postgres ]]; then
  cd "$VMDIR"
  for _ in $(seq 1 30); do docker compose exec -T postgres pg_isready -U postgres >/dev/null 2>&1 && break; sleep 2; done
  docker compose exec -T postgres sh /docker-entrypoint-initdb.d/01-bancos.sh
fi
echo
echo "Agora publique as imagens pelo GitHub Actions (homologação: push na main; produção: tag v1.2.3).
Primeiro o Keycloak (solutions-infra), depois as apps. Cada publicação sobe o seu serviço sozinha."

echo
echo "Senha inicial (troca obrigatória no 1º login) do usuário 'master' da Roots e do Swell Go e 'admin' do Swell:"
echo "  sudo grep _ADMIN_SENHA_INICIAL $ENV"
