#!/usr/bin/env bash
# Script de inicialização da VM (metadado startup-script, roda como root a CADA vez que a VM liga).
# Idempotente: instala o Docker, as atualizações de segurança automáticas e a memória de troca só na primeira vez,
# clona o solutions-infra (público) e, se a VM tem backup (metadado solutions-backup=sim), liga o backup diário.
# As apps sobem sozinhas pelo Docker (restart: unless-stopped). A preparação das apps é o vm/instalar.sh.
set -euo pipefail
PASTA=/opt/solutions
meta() { curl -fs -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1" || true; }

if ! command -v docker >/dev/null 2>&1; then
  apt-get update -q
  apt-get install -y -q ca-certificates curl git gnupg openssl unattended-upgrades
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-compose-plugin
  systemctl enable --now docker
  # atualizações de segurança do sistema todos os dias, sozinhas (sem reiniciar a VM)
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
    > /etc/apt/apt.conf.d/20auto-upgrades
fi

# 2 GB de troca: na e2-micro (1 GB) as apps usam ~910 MB e o que fica parado vai para o disco; na produção é folga
if [[ ! -f /swapfile ]]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
swapon -a || true

mkdir -p "$PASTA"
if [[ ! -d "$PASTA/solutions-infra/.git" ]]; then
  git clone -q https://github.com/thiagoaugs/solutions-infra.git "$PASTA/solutions-infra"
fi

# Backup diário do banco às 2h30 (antes do snapshot do disco, às 3h): vm/backup.sh
if [[ "$(meta solutions-backup)" == sim ]]; then
  cat > /etc/systemd/system/solutions-backup.service <<EOF
[Unit]
Description=Backup diário dos bancos (vm/backup.sh)
[Service]
Type=oneshot
ExecStart=/bin/bash $PASTA/solutions-infra/vm/backup.sh
EOF
  cat > /etc/systemd/system/solutions-backup.timer <<'EOF'
[Unit]
Description=Backup diário dos bancos às 2h30 (horário de Brasília)
[Timer]
OnCalendar=*-*-* 02:30:00 America/Sao_Paulo
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now solutions-backup.timer
fi
