#!/usr/bin/env bash
# Confere a configuração do monitoramento com as ferramentas de cada peça, nas MESMAS versões do
# vm/compose.monitoramento.yml (precisa de Docker; roda no GitHub Actions e no seu computador):
#   bash testes/monitoramento.sh
# Gera a configuração do ambiente (vm/monitoramento.sh) com um .env de exemplo, como o atualizar.sh faz na VM, e
# valida: regras e prometheus.yml (promtool), alertmanager.yml e a mensagem do Telegram (amtool), blackbox, Loki e Alloy.
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
export MSYS_NO_PATHCONV=1   # Git Bash no Windows: não converter os caminhos de dentro dos contêineres
TMP="$(mktemp -d)"
# Git Bash no Windows: caminho que o Docker Desktop enxerga (C:/...); no Linux não muda nada
command -v cygpath >/dev/null && TMP="$(cygpath -m "$TMP")"
# os contêineres gravam como root: apagar por um contêiner (rm -rf no runner falharia por permissão)
trap 'docker run --rm -v "$TMP:/t" bash:5 sh -c "rm -rf /t/*" >/dev/null 2>&1; rm -rf "$TMP"' EXIT
FALHAS=0
ok()    { echo "  ok    $*"; }
falha() { echo "  FALHA $*"; FALHAS=$((FALHAS + 1)); }
imagem() { cat "$RAIZ"/vm/compose.monitoramento.yml "$RAIZ"/vm/compose.logs.yml 2>/dev/null | sed -n "s|^ *image: *\($1:[^ ]*\).*|\1|p" | head -n 1; }
roda() {   # NOME comando...: guarda a saída e só mostra em caso de erro
  local nome="$1"; shift
  if "$@" >"$TMP/saida" 2>&1; then ok "$nome"; else falha "$nome"; sed 's/^/        /' "$TMP/saida" | tail -n 15; fi
}

PROMETHEUS=$(imagem prom/prometheus); ALERTMANAGER=$(imagem prom/alertmanager); BLACKBOX=$(imagem prom/blackbox-exporter)
GRAFANA=$(imagem grafana/grafana-oss); LOKI=$(imagem grafana/loki); ALLOY=$(imagem grafana/alloy)
for i in PROMETHEUS ALERTMANAGER BLACKBOX GRAFANA; do [[ -n "${!i}" ]] || { echo "Imagem $i não achada no compose" >&2; exit 2; }; done

echo "== configuração gerada (vm/monitoramento.sh, .env de exemplo com Telegram, heartbeat e logs)"
cp -r "$RAIZ/vm" "$TMP/vm"
rm -rf "$TMP/vm/monitoramento-gerado" "$TMP/vm/.env"
cat > "$TMP/vm/.env" <<'EOF'
AMBIENTE=homologacao
HOST_ROOTS=roots.hml.exemplo.com.br
HOST_SWELL=swell.hml.exemplo.com.br
HOST_SWELLGO=swellgo.hml.exemplo.com.br
HOST_AUTH=auth.hml.exemplo.com.br
HOST_FLEX=hml.exemplo.com.br
HOST_MONITOR=monitor.hml.exemplo.com.br
TELEGRAM_BOT_TOKEN=123456:ABC-exemplo_do_token
TELEGRAM_CHAT_ID=-1001234567890
ALERTA_HEARTBEAT_URL=https://hc-ping.com/00000000-0000-0000-0000-000000000000
LOGS=sim
EOF
# o mesmo sem logs (LOGS=nao), numa cópia à parte feita ANTES de gerar: o monitoramento.sh roda como root no
# contêiner e deixa o alertmanager.yml (com o token) ilegível para o usuário do runner, e o cp falharia
cp -r "$TMP/vm" "$TMP/vm-sem-logs"
sed -i 's/^LOGS=sim$/LOGS=nao/' "$TMP/vm-sem-logs/.env"
roda "vm/monitoramento.sh gera alvos, fontes do Grafana e alertmanager.yml" docker run --rm -v "$TMP/vm:/vm" bash:5 bash /vm/monitoramento.sh
P="$TMP/vm/monitoramento"; G="$TMP/vm/monitoramento-gerado"
roda "vm/monitoramento.sh sem logs (LOGS=nao)" docker run --rm -v "$TMP/vm-sem-logs:/vm" bash:5 bash /vm/monitoramento.sh
G0="$TMP/vm-sem-logs/monitoramento-gerado"

echo "== Prometheus ($PROMETHEUS)"
roda "regras de alerta" docker run --rm --entrypoint sh -v "$P/prometheus:/p:ro" "$PROMETHEUS" -c 'promtool check rules /p/regras/*.yml'
for caso in "com logs:$G" "sem logs:$G0"; do
  roda "prometheus.yml (alvos gerados, ${caso%%:*})" docker run --rm --entrypoint promtool -e AMBIENTE=homologacao \
    -v "$P/prometheus:/etc/prometheus:ro" -v "${caso#*:}/prometheus:/etc/prometheus-gerado:ro" "$PROMETHEUS" \
    check config /etc/prometheus/prometheus.yml
done
if grep -q '"loki:3100"' "$G/prometheus/alvos-loki.yml" && grep -q '"alloy:12345"' "$G/prometheus/alvos-alloy.yml" \
   && grep -qx '\[\]' "$G0/prometheus/alvos-loki.yml" && grep -qx '\[\]' "$G0/prometheus/alvos-alloy.yml"; then
  ok "coleta do Loki e do Alloy só com logs"
else falha "alvos do Loki/Alloy (alvos-loki.yml, alvos-alloy.yml)"; fi

echo "== Grafana ($GRAFANA): fontes de dados geradas, carregadas de verdade"
# as duas subidas usam os mesmos dados: a 2ª prova que a fonte Loki sai de um Grafana que já a tinha (a homologação)
fontes_grafana() {   # PASTA_GERADA: sobe o Grafana com as fontes e lista os nomes (pela API)
  local nome="teste-grafana-$$" _
  docker run -d --name "$nome" -e GF_SECURITY_ADMIN_PASSWORD=teste -v "teste-grafana-dados-$$:/var/lib/grafana" \
    -v "$1/grafana/datasources:/etc/grafana/provisioning/datasources:ro" "$GRAFANA" >/dev/null
  for _ in $(seq 60); do
    docker exec "$nome" wget -qO- "http://admin:teste@localhost:3000/api/datasources" 2>/dev/null && break
    sleep 2
  done
  docker logs "$nome" 2>&1 | grep -i 'provisioning' | grep -i -E 'level=(error|crit)' >&2 || true
  docker rm -f "$nome" >/dev/null
}
# baixa a imagem antes: senão o progresso do download (stderr do docker run) cai em erros-com e vira falha falsa
docker pull -q "$GRAFANA" >/dev/null
COM=$(fontes_grafana "$G" 2>"$TMP/erros-com"); SEM=$(fontes_grafana "$G0" 2>"$TMP/erros-sem")
docker volume rm "teste-grafana-dados-$$" >/dev/null
if [[ "$COM" == *'"name":"Prometheus"'* && "$COM" == *'"name":"Alertmanager"'* && "$COM" == *'"name":"Loki"'* && ! -s "$TMP/erros-com" ]]; then
  ok "com logs: Prometheus, Alertmanager e Loki"
else falha "fontes com logs"; echo "        $COM"; sed 's/^/        /' "$TMP/erros-com" | tail -n 5; fi
if [[ "$SEM" == *'"name":"Prometheus"'* && "$SEM" == *'"name":"Alertmanager"'* && "$SEM" != *'"name":"Loki"'* && ! -s "$TMP/erros-sem" ]]; then
  ok "sem logs: a fonte Loki sai (Prometheus e Alertmanager ficam)"
else falha "fontes sem logs"; echo "        $SEM"; sed 's/^/        /' "$TMP/erros-sem" | tail -n 5; fi

echo "== Alertmanager ($ALERTMANAGER)"
roda "alertmanager.yml gerado" docker run --rm --user 0 --entrypoint amtool -v "$P/alertmanager:/etc/alertmanager:ro" \
  -v "$G/alertmanager:/etc/alertmanager-gerado:ro" "$ALERTMANAGER" check-config /etc/alertmanager-gerado/alertmanager.yml
cat > "$TMP/alerta.json" <<'EOF'
{"status":"firing","commonLabels":{"alertname":"ApiComErros","ambiente":"producao","severidade":"critico"},
 "alerts":[{"status":"firing","labels":{},"annotations":{"resumo":"roots-api: 7% com erro <5xx> & cia","descricao":"teste"}}]}
EOF
if docker run --rm --entrypoint amtool -v "$P/alertmanager:/t:ro" -v "$TMP/alerta.json:/alerta.json:ro" "$ALERTMANAGER" \
     template render --template.glob='/t/*.tmpl' --template.text='{{ template "solutions.telegram" . }}' \
     --template.data=/alerta.json >"$TMP/msg" 2>&1 && grep -q '&lt;5xx&gt; &amp; cia' "$TMP/msg"; then
  ok "mensagem do Telegram (com o texto escapado para HTML)"
else falha "mensagem do Telegram"; sed 's/^/        /' "$TMP/msg" | tail -n 10; fi

echo "== Blackbox ($BLACKBOX)"
roda "blackbox.yml" docker run --rm -v "$P/blackbox:/etc/blackbox:ro" "$BLACKBOX" --config.file=/etc/blackbox/blackbox.yml --config.check

# Loki e Alloy (logs): só se estiverem no compose
if [[ -n "$LOKI" ]]; then
  echo "== Loki ($LOKI)"
  roda "loki.yml" docker run --rm -v "$P/loki:/etc/loki:ro" "$LOKI" -config.file=/etc/loki/loki.yml -verify-config
fi
if [[ -n "$ALLOY" ]]; then
  echo "== Alloy ($ALLOY)"
  roda "config.alloy" docker run --rm -v "$P/alloy:/a:ro" "$ALLOY" fmt /a/config.alloy
fi

echo "== Painéis do Grafana (JSON válido)"
for f in "$P"/grafana/paineis/*.json; do
  roda "$(basename "$f")" docker run --rm -v "$f:/p.json:ro" bash:5 sh -c 'apk add -q jq >/dev/null 2>&1; jq -e ".panels | length > 0" /p.json'
done

echo
if [[ $FALHAS -eq 0 ]]; then echo "Monitoramento: tudo certo."; else echo "Monitoramento: $FALHAS falha(s)."; exit 1; fi
