#!/usr/bin/env bash
# Carrega a configuração de um produto num ambiente. Usado pelos outros scripts:
#   source "$(dirname "$0")/ambiente.sh" swell|roots homologacao|producao
# Cada produto tem um projeto GCP por ambiente (gcp/ambientes/<produto>-<ambiente>.env).
# Produto e ambiente são OBRIGATÓRIOS (sem padrão), para ninguém publicar no lugar errado sem querer.
# Em produção, rodando num terminal (não no GitHub Actions), pede para digitar o ID do projeto.

_PRODUTO="${1:-}"
_AMBIENTE="${2:-}"
_PASTA_AMBIENTES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ambientes"

if [[ "$_PRODUTO" != "swell" && "$_PRODUTO" != "roots" ]]; then
  echo "Informe o produto: swell ou roots (ex.: bash gcp/deploy.sh swell homologacao)" >&2
  exit 1
fi
if [[ "$_AMBIENTE" != "homologacao" && "$_AMBIENTE" != "producao" ]]; then
  echo "Informe o ambiente: homologacao ou producao (ex.: bash gcp/deploy.sh $_PRODUTO homologacao)" >&2
  exit 1
fi
# shellcheck source=/dev/null
source "$_PASTA_AMBIENTES/$_PRODUTO-$_AMBIENTE.env"

if [[ "$PRODUTO" != "$_PRODUTO" || "$AMBIENTE" != "$_AMBIENTE" ]]; then
  echo "gcp/ambientes/$_PRODUTO-$_AMBIENTE.env diz PRODUTO=$PRODUTO e AMBIENTE=$AMBIENTE: corrija o arquivo" >&2
  exit 1
fi
if [[ "$PROJETO" == troque-pelo-id-do-projeto* ]]; then
  echo "Ajuste PROJETO em gcp/ambientes/$_PRODUTO-$_AMBIENTE.env" >&2
  exit 1
fi

# Valores derivados, usados pelos scripts que carregam este arquivo. Todos os recursos do projeto levam o
# prefixo do produto (swell-api, roots-keycloak, ...); dentro da aplicação continuam os nomes dela ($APP).
# shellcheck disable=SC2034
URL_PUBLICA="https://${DOMINIO:-$PROJETO.web.app}"

if [[ "$AMBIENTE" == "producao" && -z "${CI:-}" && -t 0 ]]; then
  echo "ATENÇÃO: você está mexendo na PRODUÇÃO do $PRODUTO ($PROJETO)."
  read -r -p "Digite o ID do projeto para confirmar: " _confirmacao
  [[ "$_confirmacao" == "$PROJETO" ]] || { echo "Cancelado."; exit 1; }
fi
unset _PRODUTO _AMBIENTE _PASTA_AMBIENTES _confirmacao
