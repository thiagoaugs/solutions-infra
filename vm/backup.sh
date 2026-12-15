#!/usr/bin/env bash
# Cópia diária do banco NA VM (todos os bancos: roots, praia, swellgo e keycloak), em /opt/solutions/backups, por 7 dias.
# Só quando o banco é o contêiner postgres: com Cloud SQL (produção) o backup é o automático dele, e isto não faz nada.
# Roda pelo timer solutions-backup (vm/inicializar.sh liga o timer quando a VM tem SNAPSHOT_DIAS > 0) um pouco antes
# do snapshot diário do disco, que leva estas cópias junto para fora da VM (guardadas por SNAPSHOT_DIAS dias).
# Restaurar: gunzip -c ARQUIVO | sudo docker compose exec -T postgres psql -U postgres   (num banco vazio)
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Rode como root: sudo bash $0" >&2; exit 1; }
VMDIR="$(cd "$(dirname "$0")" && pwd)"
DESTINO=/opt/solutions/backups
mkdir -p "$DESTINO" && chmod 700 "$DESTINO"
ARQUIVO="$DESTINO/bancos-$(date +%Y-%m-%d_%H%M).sql.gz"

cd "$VMDIR"
DB_HOST=$(grep '^DB_HOST=' .env | cut -d= -f2- || true)
if [[ -n "$DB_HOST" && "$DB_HOST" != postgres ]]; then
  echo "Banco no Cloud SQL ($DB_HOST): backup automático diário do próprio Cloud SQL (gcloud sql backups list)."
  exit 0
fi
docker compose exec -T postgres pg_dumpall -U postgres --clean --if-exists | gzip > "$ARQUIVO.tmp"
mv "$ARQUIVO.tmp" "$ARQUIVO"
find "$DESTINO" -name 'bancos-*.sql.gz' -mtime +7 -delete
echo "Backup: $ARQUIVO ($(du -h "$ARQUIVO" | cut -f1))"
