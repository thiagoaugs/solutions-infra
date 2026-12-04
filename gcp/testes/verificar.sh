#!/usr/bin/env bash
# Verificação dos scripts de infra SEM acessar o GCP (roda no GitHub Actions e no seu computador):
#   bash gcp/testes/verificar.sh
# 1. sintaxe de todos os scripts;  2. valores obrigatórios em cada produto/ambiente;  3. proteção de produto/ambiente;
# 3b. realms do Keycloak;  4. arquivos do Cloud Run gerados para cada produto/ambiente;
# 5. fluxos do despertador com um gcloud simulado.
set -uo pipefail
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0
ok()    { echo "  ok    $*"; }
falha() { echo "  FALHA $*"; FALHAS=$((FALHAS + 1)); }

echo "== 1. sintaxe dos scripts"
while IFS= read -r f; do
  if bash -n "$f" 2>"$TMP/erro"; then ok "${f#"$RAIZ"/}"; else falha "${f#"$RAIZ"/}: $(cat "$TMP/erro")"; fi
done < <(find "$RAIZ/gcp" -name '*.sh' | sort)

echo "== 2. valores obrigatórios em cada produto/ambiente (gcp/ambientes/<produto>-<ambiente>.env)"
OBRIGATORIOS=(PRODUTO APP AMBIENTE PROJETO REGIAO INSTANCIA_SQL SQL_TIER SQL_BACKUPS MAX_API DADOS_EXEMPLO REDE SUBREDE
              SUBREDE_FAIXA GITHUB_REF_CONDICAO HORA_ACORDAR HORA_HIBERNAR DIAS FUSO SERVICOS_SEMPRE_PRONTOS MIN_INSTANCIAS
              HORAS_EXTRAS_PADRAO)
for env in "$RAIZ"/gcp/ambientes/*.env; do
  nome="$(basename "$env" .env)"
  faltando=$( (set +u; # shellcheck source=/dev/null
               source "$env"; for v in "${OBRIGATORIOS[@]}"; do [[ -n "${!v:-}" ]] || printf '%s ' "$v"; done) )
  if [[ -n "$faltando" ]]; then falha "$nome: faltam $faltando"; continue; fi
  # shellcheck source=/dev/null
  IFS='|' read -r produto app servicos < <(source "$env"; echo "$PRODUTO|$APP|$SERVICOS_SEMPRE_PRONTOS")
  # shellcheck source=/dev/null
  [[ "$(source "$env"; echo "$PRODUTO-$AMBIENTE")" == "$nome" ]] || { falha "$nome: PRODUTO/AMBIENTE dentro do arquivo não batem com o nome"; continue; }
  [[ -f "$RAIZ/gcp/servicos/$produto-api.yaml" ]] || { falha "$nome: falta gcp/servicos/$produto-api.yaml"; continue; }
  [[ -f "$RAIZ/keycloak/realm-$app.json" ]] || { falha "$nome: falta keycloak/realm-$app.json"; continue; }
  # o despertador só pode mexer nos serviços do próprio produto
  for s in ${servicos//,/ }; do [[ "$s" == "$produto-"* ]] || falha "$nome: SERVICOS_SEMPRE_PRONTOS tem '$s' (de outro produto?)"; done
  ok "$nome"
done

echo "== 3. proteção de produto/ambiente (sem eles ou com nome errado, nada roda)"
for args in "" "swell" "swell staging" "loja homologacao" "homologacao swell"; do
  # shellcheck disable=SC2086  # separa produto e ambiente de propósito
  if (bash "$RAIZ/gcp/ambiente.sh" $args) >/dev/null 2>&1; then falha "ambiente.sh aceitou '$args'"; else ok "ambiente.sh recusa '${args:-(vazio)}'"; fi
done
# produto desconhecido para antes de qualquer chamada ao GCP (gcloud de mentira que falha se for chamado)
mkdir -p "$TMP/sem-gcloud"; printf '#!/usr/bin/env bash\necho "gcloud chamado" >&2; exit 99\n' > "$TMP/sem-gcloud/gcloud"
chmod +x "$TMP/sem-gcloud/gcloud"
if PATH="$TMP/sem-gcloud:$PATH" bash "$RAIZ/gcp/deploy.sh" loja homologacao >"$TMP/saida" 2>&1; then
  falha "deploy.sh aceitou o produto 'loja'"
elif grep -q "Informe o produto" "$TMP/saida"; then ok "deploy.sh recusa produto desconhecido sem chamar o GCP"
else falha "deploy.sh com produto 'loja': $(tail -1 "$TMP/saida")"; fi

echo "== 3b. realms do Keycloak (keycloak/realm-<app>.json, um por produto)"
TEM_PY=0; python3 -c 'import json' 2>/dev/null && TEM_PY=1
[[ $TEM_PY == 1 ]] || echo "  (sem python3: não conferi se os JSONs são válidos)"
grep -q '^COPY realm.json ' "$RAIZ/keycloak/Dockerfile" || falha "keycloak/Dockerfile não copia realm.json"
for realm in "$RAIZ"/keycloak/realm-*.json; do
  nome="$(basename "$realm")"
  if [[ $TEM_PY == 1 ]] && ! python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$realm" 2>"$TMP/erro"; then
    falha "$nome: JSON inválido: $(tail -1 "$TMP/erro")"; continue
  fi
  # cada ${VARIAVEL} do realm precisa chegar ao contêiner do Keycloak (senão o import grava o texto literal)
  faltam=""
  for v in $(grep -o '\${[A-Z_]*}' "$realm" | tr -d '${}' | sort -u); do
    grep -q "name: $v$" "$RAIZ/gcp/servicos/keycloak.yaml" || faltam="$faltam $v"
  done
  if [[ -n "$faltam" ]]; then falha "$nome: variáveis sem valor no keycloak.yaml:$faltam"; else ok "$nome"; fi
done

echo "== 4. arquivos do Cloud Run gerados para cada produto/ambiente"
# mesma lista do gcp/deploy.sh
VARS='${PRODUTO} ${AMBIENTE} ${MAX_API} ${DADOS_EXEMPLO} ${PROJETO} ${REGIAO} ${REDE} ${SUBREDE} ${IP_SQL} ${URL_PUBLICA} ${URL_KEYCLOAK} ${ADMIN_EMAIL} ${IMAGEM_API} ${IMAGEM_KEYCLOAK} ${MIN_API} ${MIN_KEYCLOAK}'
if [[ "$(grep -o "^VARS='[^']*'" "$RAIZ/gcp/deploy.sh")" == "VARS='$VARS'" ]]; then ok "lista de variáveis igual à do deploy.sh"
else falha "a lista VARS do deploy.sh mudou: atualize a deste teste"; fi
if ! command -v envsubst >/dev/null; then
  echo "  (sem envsubst nesta máquina: etapa pulada)"
else
  TEM_YAML=0; python3 -c 'import yaml' 2>/dev/null && TEM_YAML=1
  for env in "$RAIZ"/gcp/ambientes/*.env; do
    nome="$(basename "$env" .env)"
    # shellcheck source=/dev/null
    produto="$(source "$env"; echo "$PRODUTO")"
    for servico in "$RAIZ/gcp/servicos/keycloak.yaml" "$RAIZ/gcp/servicos/$produto-api.yaml"; do
      saida="$TMP/$nome-$(basename "$servico")"
      ( set -a; set +u
        # shellcheck source=/dev/null
        source "$env"
        export IP_SQL=10.0.0.3 URL_PUBLICA=https://exemplo.web.app URL_KEYCLOAK=https://kc.exemplo
        export IMAGEM_API=img:1 IMAGEM_KEYCLOAK=img:1 MIN_API=1 MIN_KEYCLOAK=1
        envsubst "$VARS" < "$servico" > "$saida" )
      sobrou=$(grep -v '^[[:space:]]*#' "$saida" | grep -o '\${[A-Z_]*}' | sort -u | tr '\n' ' ')
      if [[ -n "$sobrou" ]]; then falha "$nome/$(basename "$servico"): sem valor para $sobrou"; continue; fi
      if [[ $TEM_YAML == 1 ]] && ! python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$saida" 2>"$TMP/erro"; then
        falha "$nome/$(basename "$servico"): YAML inválido: $(tail -1 "$TMP/erro")"; continue
      fi
      # o serviço gerado leva o nome do produto (nunca publica um serviço com o nome do outro)
      grep -q "^  name: $produto-" "$saida" || { falha "$nome/$(basename "$servico"): nome do serviço não começa com $produto-"; continue; }
      ok "$nome/$(basename "$servico")"
    done
  done
  [[ $TEM_YAML == 1 ]] || echo "  (sem python3+yaml: só conferi as variáveis, não o YAML)"
fi

echo "== 5. despertador com gcloud simulado (como o real: rótulos do Cloud SQL só no beta)"
mkdir -p "$TMP/bin" "$TMP/estado"
cat > "$TMP/bin/gcloud" <<'FALSO'
#!/usr/bin/env bash
E="$ESTADO"; args="$*"; beta=0
[[ "$1" == beta ]] && { beta=1; shift; args="$*"; }
case "$args" in
  "sql operations list"*) cat "$E/pendente" ;;
  "sql operations wait"*)
    op=$(echo "$args" | awk '{print $4}')
    if [[ -f "$E/op-$op" ]]; then cat "$E/op-$op" > "$E/banco"; rm "$E/op-$op"; fi
    # como no Cloud SQL: o rótulo de um patch assíncrono só vale quando a operação termina
    if [[ -f "$E/op-$op-rotulo" ]]; then cat "$E/op-$op-rotulo" > "$E/rotulo"; rm "$E/op-$op-rotulo"; fi
    : > "$E/pendente" ;;
  "sql instances patch"*)
    if [[ "$args" == *labels* && $beta == 0 ]]; then echo "ERROR: unrecognized arguments: --*-labels" >&2; exit 2; fi
    if [[ "$args" == *"--async"* ]]; then
      op="op$RANDOM"
      if [[ "$args" =~ --activation-policy=([A-Z]+) ]]; then echo "${BASH_REMATCH[1]}" > "$E/op-$op"; fi
      if [[ "$args" == *"--remove-labels=acordado_ate"* ]]; then : > "$E/rotulo"; fi
      if [[ "$args" =~ --update-labels=acordado_ate=([0-9]+) ]]; then echo "${BASH_REMATCH[1]}" > "$E/op-$op-rotulo"; fi
      echo "$op"; echo "$op" >> "$E/pendente"; exit 0
    fi
    if [[ "$args" =~ --update-labels=acordado_ate=([0-9]+) ]]; then echo "${BASH_REMATCH[1]}" > "$E/rotulo"; fi ;;
  "sql instances describe"*userLabels*) cat "$E/rotulo" ;;
  "sql instances describe"*activationPolicy*) cat "$E/banco" ;;
  "run services describe"*"--format=json"*) echo "{\"autoscaling.knative.dev/minScale\": \"$(cat "$E/min" 2>/dev/null || echo 0)\"}" ;;
  "run services describe"*latestCreatedRevisionName*)
    printf '%s\t%s\n' "$(cat "$E/criada" 2>/dev/null || echo rev0)" "$(cat "$E/pronta" 2>/dev/null || echo rev0)" ;;
  "run services describe"*) echo ok ;;
  "run services update"*)
    # cada mudança de mínimo cria uma revisão nova; o modelo do serviço muda mesmo se ela não subir
    rev="rev$RANDOM"; echo "$rev" > "$E/criada"
    if [[ "$args" =~ --min-instances=([0-9]+) ]]; then echo "${BASH_REMATCH[1]}" > "$E/min"; fi
    # sem --async o gcloud espera a revisão subir, e a API não sobe com o banco desligado
    if [[ "$args" != *"--async"* && "$(cat "$E/banco")" != ALWAYS ]]; then
      echo "ERROR: The user-provided container failed the configured startup probe checks." >&2; exit 1
    fi
    echo "$rev" > "$E/pronta" ;;
esac
exit 0
FALSO
chmod +x "$TMP/bin/gcloud"
echo NEVER > "$TMP/estado/banco"; : > "$TMP/estado/rotulo"; : > "$TMP/estado/pendente"
despertador() {   # ação [horas] — AGORA_TESTE: madrugada (fora do horário); DIAS=0: nunca liga sozinho
  env ESTADO="$TMP/estado" PATH="$TMP/bin:$PATH" PROJETO=teste REGIAO=southamerica-east1 INSTANCIA_SQL=swell-db \
      SERVICOS=swell-keycloak DIAS=0 AGORA_TESTE=1795400000 bash "$RAIZ/gcp/despertador/despertador.sh" "$@" >"$TMP/saida" 2>&1
}
estado() {   # o tempo passa: operações que o despertador deixou seguindo sozinhas (ex.: desligar o banco) terminam
  local f
  for f in "$TMP"/estado/op-*; do
    [[ -f "$f" ]] || continue
    if [[ "$f" == *-rotulo ]]; then cat "$f" > "$TMP/estado/rotulo"; else cat "$f" > "$TMP/estado/banco"; fi
    rm "$f"
  done
  : > "$TMP/estado/pendente"
  echo "banco=$(cat "$TMP/estado/banco") min=$(cat "$TMP/estado/min" 2>/dev/null || echo 0) rotulo=$(cat "$TMP/estado/rotulo")"; }
confere() {   # descrição esperado
  local atual; atual="$(estado)"
  if [[ "$atual" == "$2" ]]; then ok "$1"; else falha "$1: esperado [$2], ficou [$atual]"; sed 's/^/          /' "$TMP/saida"; fi
}
echo "op-anterior" > "$TMP/estado/pendente"
despertador acordar 2;  confere "acordar 2h fora do horário (com operação do banco em andamento)" "banco=ALWAYS min=1 rotulo=1795407200"
despertador verificar;  confere "verificar dentro do prazo mantém ligado" "banco=ALWAYS min=1 rotulo=1795407200"
despertador hibernar;   confere "hibernar desliga tudo e apaga o prazo" "banco=NEVER min=0 rotulo="
despertador verificar;  confere "verificar fora do horário mantém hibernado" "banco=NEVER min=0 rotulo="
# corrida: o "verificar" do agendamento roda enquanto um "acordar" manual ainda está ligando o banco.
# Antes, o prazo só era gravado no fim do acordar e esse verificar hibernava o ambiente que acabara de acordar.
echo ALWAYS > "$TMP/estado/op-acordando"; echo 1795407200 > "$TMP/estado/op-acordando-rotulo"
echo acordando > "$TMP/estado/pendente"
despertador verificar;  confere "verificar durante um acordar em andamento não hiberna" "banco=ALWAYS min=0 rotulo=1795407200"
despertador acordar 2;  confere "acordar com o banco já ligado renova o prazo e as instâncias" "banco=ALWAYS min=1 rotulo=1795407200"
despertador hibernar;   confere "hibernar de novo" "banco=NEVER min=0 rotulo="
despertador acordar 2
despertador hibernar
if grep -q "segue sozinho" "$TMP/saida"; then ok "hibernar não fica esperando o banco terminar de desligar"
else falha "hibernar esperou o banco desligar"; fi
despertador acordar 2;  confere "acordar logo depois de hibernar (desligamento ainda em andamento)" "banco=ALWAYS min=1 rotulo=1795407200"
despertador hibernar;   confere "hibernar no fim" "banco=NEVER min=0 rotulo="
if grep -q -- "-> 0" "$TMP/saida"; then ok "hibernar zera o mínimo esperando a revisão subir (antes de desligar o banco)"
else falha "hibernar não zerou o mínimo"; fi
# preso: a revisão com mínimo 0 falhou ao subir (o banco desligou no meio), o tráfego ficou na antiga com mínimo 1 e
# sem banco (loop de reinício cobrado o dia todo). O modelo do serviço já diz 0, e antes o despertador não via nada.
echo revFalhou > "$TMP/estado/criada"; echo revAntiga > "$TMP/estado/pronta"
if despertador verificar; then falha "verificar preso numa revisão que falhou terminou sem erro"
else confere "revisão presa: liga o banco para destravar e avisa com erro" "banco=ALWAYS min=0 rotulo="; fi
despertador verificar;  confere "na execução seguinte zera o mínimo e hiberna" "banco=NEVER min=0 rotulo="
if [[ "$(cat "$TMP/estado/criada")" == "$(cat "$TMP/estado/pronta")" ]]; then ok "o tráfego saiu da revisão presa"
else falha "continuou preso na revisão antiga"; fi
if despertador acao-invalida; then falha "despertador aceitou ação inválida"; else ok "despertador recusa ação inválida"; fi

echo
if [[ $FALHAS -eq 0 ]]; then echo "Tudo certo."; else echo "$FALHAS falha(s)."; exit 1; fi
