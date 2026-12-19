#!/usr/bin/env bash
# Verificação da infra das VMs SEM acessar o GCP (roda no GitHub Actions e no seu computador):
#   bash testes/verificar.sh
# 1. sintaxe de todos os scripts;  2. valores obrigatórios de cada ambiente (vm/<ambiente>.env);
# 3. proteção de ambiente e serviço no publicar.sh (nada chega ao GCP com nome errado)
#    e novas tentativas quando o SSH falha;
# 4. realms do Keycloak: JSON válido e cada ${VARIAVEL} com valor no contêiner (vm/compose.yml).
# As configurações do monitoramento (Prometheus, Alertmanager, Loki, Alloy) são conferidas pelas ferramentas de cada
# um, em contêiner, no workflow .github/workflows/verificar.yml.
set -uo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FALHAS=0
ok()    { echo "  ok    $*"; }
falha() { echo "  FALHA $*"; FALHAS=$((FALHAS + 1)); }

echo "== 1. sintaxe dos scripts"
while IFS= read -r f; do
  if bash -n "$f" 2>"$TMP/erro"; then ok "${f#"$RAIZ"/}"; else falha "${f#"$RAIZ"/}: $(cat "$TMP/erro")"; fi
done < <(find "$RAIZ" -name '*.sh' -not -path '*/.git/*' | sort)

echo "== 2. valores obrigatórios de cada ambiente (vm/<ambiente>.env)"
OBRIGATORIOS=(AMBIENTE PROJETO REGIAO ZONA VM MAQUINA PROVISIONAMENTO DISCO_GB DISCO_TIPO SNAPSHOT_DIAS NOME_IP
              GITHUB_REPOS GITHUB_REF_CONDICAO CONTA_DEPLOY)
for nome in homologacao producao; do
  env="$RAIZ/vm/$nome.env"
  [[ -f "$env" ]] || { falha "falta vm/$nome.env"; continue; }
  faltando=$( (set +u; # shellcheck source=/dev/null
               source "$env"; for v in "${OBRIGATORIOS[@]}"; do [[ -n "${!v:-}" ]] || printf '%s ' "$v"; done) )
  if [[ -n "$faltando" ]]; then falha "$nome: faltam $faltando"; continue; fi
  # shellcheck source=/dev/null
  [[ "$(source "$env"; echo "$AMBIENTE")" == "$nome" ]] || { falha "$nome: AMBIENTE dentro do arquivo não bate com o nome"; continue; }
  ok "$nome"
done
# produção: banco no Cloud SQL e publicação só por tag de versão
# shellcheck source=/dev/null
( source "$RAIZ/vm/producao.env"; [[ -n "${CLOUDSQL_INSTANCIA:-}" ]] ) && ok "produção usa Cloud SQL" || falha "producao.env sem CLOUDSQL_INSTANCIA"
grep -q "^GITHUB_REF_CONDICAO=\"assertion.ref.startsWith('refs/tags/v')\"" "$RAIZ/vm/producao.env" \
  && ok "produção só publica por tag v*" || falha "producao.env: GITHUB_REF_CONDICAO não é a de tags v*"

echo "== 3. proteção de ambiente e serviço (sem chamar o GCP)"
mkdir -p "$TMP/sem-gcloud"; printf '#!/usr/bin/env bash\necho "gcloud chamado" >&2; exit 99\n' > "$TMP/sem-gcloud/gcloud"
chmod +x "$TMP/sem-gcloud/gcloud"
for args in "" "staging roots-api ." "homologacao loja-api ." "producao" ; do
  # shellcheck disable=SC2086  # separa os argumentos de propósito
  PATH="$TMP/sem-gcloud:$PATH" bash "$RAIZ/vm/publicar.sh" $args >"$TMP/saida" 2>&1; codigo=$?
  if [[ $codigo -eq 0 ]]; then falha "publicar.sh aceitou '$args'"
  elif grep -q "gcloud chamado" "$TMP/saida"; then falha "publicar.sh '$args' chegou a chamar o gcloud"
  else ok "publicar.sh recusa '${args:-(vazio)}' sem chamar o GCP"; fi
done

# SSH instável: repete a conexão e o envio, desiste depois de 4 vezes e nunca repete a subida do serviço.
# gcloud e docker de mentira: anotam cada chamada, e as primeiras FALHAR_* de cada tipo devolvem 255, como o ssh.
mkdir -p "$TMP/falsos"
cat > "$TMP/falsos/gcloud" <<'FALSO'
#!/usr/bin/env bash
case "$*" in
  *"instances describe"*) echo RUNNING; exit 0 ;;
  *"docker load"*) tipo=ENVIO; cat >/dev/null ;;
  *atualizar.sh*) tipo=SUBIDA ;;
  *) tipo=CONEXAO ;;
esac
echo "$tipo" >> "$CHAMADAS"
limite="FALHAR_$tipo"
[[ $(grep -c "^$tipo$" "$CHAMADAS") -gt ${!limite:-0} ]] || exit 255
FALSO
cat > "$TMP/falsos/docker" <<'FALSO'
#!/usr/bin/env bash
case "$1" in image) echo 1000 ;; save) echo imagem ;; esac
FALSO
chmod +x "$TMP/falsos/gcloud" "$TMP/falsos/docker"
publicacao() {   # DESCRIÇÃO CÓDIGO(0|1) CONEXÕES ENVIOS SUBIDAS [FALHAR_...=n]
  local nome="$1" sucesso="$2" esperado="$3 $4 $5" codigo=0 n; shift 5
  : > "$TMP/chamadas"
  env "$@" CHAMADAS="$TMP/chamadas" PUBLICAR_PAUSA=0 PATH="$TMP/falsos:$PATH" \
    bash "$RAIZ/vm/publicar.sh" homologacao swellgo-front . >"$TMP/saida" 2>&1 || codigo=1
  n="$(grep -c '^CONEXAO$' "$TMP/chamadas") $(grep -c '^ENVIO$' "$TMP/chamadas") $(grep -c '^SUBIDA$' "$TMP/chamadas")"
  if [[ "$codigo" == "$sucesso" && "$n" == "$esperado" ]]; then ok "publicar.sh: $nome"
  else falha "publicar.sh: $nome (código $codigo; conexões, envios e subidas: $n; esperado $esperado)"; fi
}
publicacao "sem falha, envia e sobe uma vez" 0 2 1 1 FALHAR_ENVIO=0
publicacao "conexão falha 2 vezes e depois vai" 0 4 1 1 FALHAR_CONEXAO=2
publicacao "envio cai 1 vez e é repetido" 0 2 2 1 FALHAR_ENVIO=1
publicacao "sem conexão, desiste na 4ª e não sobe nada" 1 4 0 0 FALHAR_CONEXAO=9
publicacao "envio sempre falhando, não sobe nada" 1 1 4 0 FALHAR_ENVIO=9
publicacao "erro na subida não é repetido" 1 2 1 1 FALHAR_SUBIDA=9

echo "== 4. realms do Keycloak (keycloak/realm-<app>.json, todos no mesmo contêiner)"
TEM_PY=0; python3 -c 'import json' 2>/dev/null && TEM_PY=1
[[ $TEM_PY == 1 ]] || echo "  (sem python3: não conferi se os JSONs são válidos)"
# o vm/keycloak.Dockerfile troca ${REALM_...} por ${ROOTS_REALM_...} / ${SWELL_REALM_...} / ${SWELLGO_REALM_...}; o compose dá os valores
for par in roots:ROOTS praia:SWELL swellgo:SWELLGO; do
  app="${par%%:*}"; prefixo="${par#*:}"; realm="$RAIZ/keycloak/realm-$app.json"
  [[ -f "$realm" ]] || { falha "falta keycloak/realm-$app.json"; continue; }
  if [[ $TEM_PY == 1 ]] && ! python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$realm" 2>"$TMP/erro"; then
    falha "realm-$app.json: JSON inválido: $(tail -1 "$TMP/erro")"; continue
  fi
  grep -q "realm-$app.json" "$RAIZ/vm/keycloak.Dockerfile" || { falha "vm/keycloak.Dockerfile não copia realm-$app.json"; continue; }
  faltam=""
  for v in $(grep -o '\${[A-Z_]*}' "$realm" | tr -d '${}' | sort -u); do
    [[ "$v" == REALM_* ]] || { faltam="$faltam $v(sem prefixo REALM_)"; continue; }
    grep -q "^ *${prefixo}_$v:" "$RAIZ/vm/compose.yml" || faltam="$faltam ${prefixo}_$v"
  done
  # cada variável sem valor faria o import gravar o texto literal "${...}" no realm
  if [[ -n "$faltam" ]]; then falha "realm-$app.json: sem valor no vm/compose.yml:$faltam"; else ok "realm-$app.json"; fi
done

echo
if [[ $FALHAS -eq 0 ]]; then echo "Tudo certo."; else echo "$FALHAS falha(s)."; exit 1; fi
