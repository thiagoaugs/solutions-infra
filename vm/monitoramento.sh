#!/usr/bin/env bash
# Gera a configuração do monitoramento que depende do ambiente (chamado pelo vm/atualizar.sh, na VM, como root):
#   monitoramento-gerado/prometheus/alvos-https.yml    endereços públicos que o blackbox testa
#   monitoramento-gerado/prometheus/alvos-loki.yml, alvos-alloy.yml   coleta do Loki e do Alloy (vazios sem logs)
#   monitoramento-gerado/grafana/datasources/fontes.yml  fontes do Grafana (monitoramento/grafana/fontes.yml + Loki)
#   monitoramento-gerado/alertmanager/alertmanager.yml canal dos alertas (Telegram) e heartbeat, com o token
# Os dois ficam só na VM (fora do git: o repositório é público). Lê do vm/.env:
#   HOST_ROOTS, HOST_SWELL, HOST_SWELLGO, HOST_AUTH, HOST_FLEX, HOST_MONITOR, AMBIENTE, LOGS  (o atualizar.sh preenche)
#   TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID   (você põe à mão; vazio = alertas só no Grafana). Ver docs/observabilidade.md
#   ALERTA_HEARTBEAT_URL                   (opcional) URL de ping do healthchecks.io: avisa se a VM inteira cair
# Uso: bash vm/monitoramento.sh   (o atualizar.sh reinicia o monitoramento se algo mudou)
set -euo pipefail
VMDIR="$(cd "$(dirname "$0")" && pwd)"
ENV="$VMDIR/.env"
[[ -f "$ENV" ]] || { echo "Falta $ENV" >&2; exit 1; }
valor() { grep "^$1=" "$ENV" | tail -n 1 | cut -d= -f2- || true; }
GERADO="$VMDIR/monitoramento-gerado"
mkdir -p "$GERADO/prometheus" "$GERADO/alertmanager" "$GERADO/grafana/datasources"

gravar() {   # ARQUIVO DONO MODO: grava o stdin no arquivo só se o conteúdo mudou
  local novo; novo="$(cat)"
  if [[ ! -f "$1" || "$(cat "$1")" != "$novo" ]]; then
    printf '%s\n' "$novo" > "$1.tmp" && mv "$1.tmp" "$1"
  fi
  chown "$2" "$1"; chmod "$3" "$1"
}

AMBIENTE=$(valor AMBIENTE)
HOST_ROOTS=$(valor HOST_ROOTS); HOST_SWELL=$(valor HOST_SWELL); HOST_SWELLGO=$(valor HOST_SWELLGO); HOST_AUTH=$(valor HOST_AUTH)
HOST_FLEX=$(valor HOST_FLEX); HOST_MONITOR=$(valor HOST_MONITOR)

# ---------------------------------------------------------------- alvos do blackbox
# Telas (landing e app), a API pública de cada produto (passa por Caddy → API → resposta), Keycloak e site da Flex
gravar "$GERADO/prometheus/alvos-https.yml" 65534 644 <<EOF
# Gerado por vm/monitoramento.sh ($AMBIENTE). Não edite: mude o script.
- targets:
    - https://$HOST_ROOTS/
    - https://$HOST_ROOTS/app/
    - https://$HOST_ROOTS/api/public/auth-config
  labels: { produto: roots }
- targets:
    - https://$HOST_SWELL/
    - https://$HOST_SWELL/app/
    - https://$HOST_SWELL/api/public/auth-config
  labels: { produto: swell }
- targets:
    - https://$HOST_SWELLGO/landing/
    - https://$HOST_SWELLGO/app/
    - https://$HOST_SWELLGO/itacareDestino/
    - https://$HOST_SWELLGO/api/public/auth-config
  labels: { produto: swellgo }
- targets:
    - https://$HOST_AUTH/realms/roots/.well-known/openid-configuration
    - https://$HOST_AUTH/realms/praia/.well-known/openid-configuration
    - https://$HOST_AUTH/realms/swellgo/.well-known/openid-configuration
  labels: { produto: keycloak }
- targets:
    - https://$HOST_FLEX/
  labels: { produto: flex }
- targets:
    - https://$HOST_MONITOR/api/health
  labels: { produto: monitoramento }
EOF

# ---------------------------------------------------------------- logs (Loki e Alloy): só onde LOGS=sim
LOGS=$(valor LOGS)
for s in loki:3100 alloy:12345; do
  if [[ "$LOGS" == sim ]]; then
    printf '# Gerado por vm/monitoramento.sh (%s, LOGS=sim).\n- targets: ["%s"]\n' "$AMBIENTE" "$s"
  else
    printf '# Gerado por vm/monitoramento.sh (%s): sem logs neste ambiente (LOGS=%s).\n[]\n' "$AMBIENTE" "$LOGS"
  fi | gravar "$GERADO/prometheus/alvos-${s%%:*}.yml" 65534 644
done
{
  cat "$VMDIR/monitoramento/grafana/fontes.yml"
  if [[ "$LOGS" == sim ]]; then
    cat <<'FIM'
  # Logs dos contêineres (Explorar › Loki, ou o painel "Visão geral"). Rótulos: servico, ambiente, stream
  - name: Loki
    uid: loki
    type: loki
    access: proxy
    url: http://loki:3100
    editable: false
    jsonData:
      maxLines: 1000
FIM
  else
    cat <<'FIM'
# sem logs neste ambiente (LOGS do vm/.env): tira a fonte Loki, se veio de antes
deleteDatasources:
  - name: Loki
    orgId: 1
FIM
  fi
} | gravar "$GERADO/grafana/datasources/fontes.yml" 472 644

# ---------------------------------------------------------------- alertmanager
TOKEN=$(valor TELEGRAM_BOT_TOKEN)
CHAT=$(valor TELEGRAM_CHAT_ID)
HEARTBEAT=$(valor ALERTA_HEARTBEAT_URL)
ALERTAS=nenhum
if [[ -n "$TOKEN" && -n "$CHAT" ]]; then
  if [[ "$CHAT" =~ ^-?[0-9]+$ && "$TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
    ALERTAS=telegram
  else
    echo "    (aviso: TELEGRAM_BOT_TOKEN ou TELEGRAM_CHAT_ID inválido no .env: alertas só no Grafana)" >&2
  fi
elif [[ -n "$TOKEN$CHAT" ]]; then
  echo "    (aviso: falta TELEGRAM_BOT_TOKEN ou TELEGRAM_CHAT_ID no .env: alertas só no Grafana)" >&2
fi
PULSO=nenhum
if [[ -n "$HEARTBEAT" ]]; then
  if [[ "$HEARTBEAT" =~ ^https://[^[:space:]\'\"]+$ ]]; then PULSO=heartbeat
  else echo "    (aviso: ALERTA_HEARTBEAT_URL precisa ser https://...: heartbeat desligado)" >&2; fi
fi

{
  cat <<EOF
# Gerado por vm/monitoramento.sh ($AMBIENTE) a partir do vm/.env. Não edite: mude o .env ou o script.
templates: ["/etc/alertmanager/*.tmpl"]

route:
  receiver: $ALERTAS
  group_by: [alertname, ambiente]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
  routes:
    # "estou vivo" a cada minuto para o serviço externo (regra Heartbeat)
    - matchers: ['severidade="heartbeat"']
      receiver: $PULSO
      group_wait: 0s
      group_interval: 1m
      repeat_interval: 1m
    # crítico: repete de hora em hora enquanto não resolver
    - matchers: ['severidade="critico"']
      receiver: $ALERTAS
      repeat_interval: 1h

# o alerta mais grave cala o mais leve sobre a mesma coisa
inhibit_rules:
  - source_matchers: ['alertname="VMMemoriaAcabando"']
    target_matchers: ['alertname="VMMemoriaAlta"']
  - source_matchers: ['alertname="VMDiscoAcabando"']
    target_matchers: ['alertname=~"VMDiscoAlto|VMDiscoEnchendoRapido"']
  - source_matchers: ['alertname="EnderecoForaDoAr"']
    target_matchers: ['alertname=~"EnderecoLento|CertificadoVencendo"']
    equal: [instance]
  - source_matchers: ['alertname="BancoForaDoAr"']
    target_matchers: ['alertname="ApiSemConexaoNoBanco"']

receivers:
  - name: nenhum
EOF
  if [[ "$ALERTAS" == telegram ]]; then
    # link para o Grafana no fim da mensagem (linha em branco no YAML = quebra de linha no texto)
    LINK=""
    [[ -n "$HOST_MONITOR" ]] && LINK=$'\n\n'"<a href=\"https://$HOST_MONITOR\">Grafana</a>"
    cat <<EOF
  - name: telegram
    telegram_configs:
      - bot_token: '$TOKEN'
        chat_id: $CHAT
        parse_mode: HTML
        send_resolved: true
        message: '{{ template "solutions.telegram" . }}$LINK'
EOF
  fi
  if [[ "$PULSO" == heartbeat ]]; then
    cat <<EOF
  - name: heartbeat
    webhook_configs:
      - url: '$HEARTBEAT'
        send_resolved: false
EOF
  fi
} | gravar "$GERADO/alertmanager/alertmanager.yml" 65534 600

echo "==> alertas: $([[ $ALERTAS == telegram ]] && echo "Telegram (chat $CHAT)" || echo "só no Grafana (sem TELEGRAM_BOT_TOKEN/TELEGRAM_CHAT_ID no .env)"); heartbeat: $([[ $PULSO == heartbeat ]] && echo ligado || echo desligado)"
