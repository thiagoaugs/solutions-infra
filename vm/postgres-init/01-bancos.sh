#!/bin/sh
# Executado pelo contêiner do PostgreSQL só na PRIMEIRA criação do volume (vm/compose.yml).
# Um Postgres para as duas apps. Senhas: variáveis do contêiner, vindas do vm/.env (só letras e números).
#   <app>_owner  dono do schema (Flyway). CREATEROLE: a migração cria o usuário da aplicação (<app>_app, sujeito ao RLS).
#   keycloak     banco do Keycloak único (realms roots e praia).
set -eu
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" <<SQL
CREATE ROLE roots_owner LOGIN CREATEROLE PASSWORD '$ROOTS_OWNER_SENHA';
CREATE DATABASE roots OWNER roots_owner;
CREATE ROLE praia_owner LOGIN CREATEROLE PASSWORD '$SWELL_OWNER_SENHA';
CREATE DATABASE praia OWNER praia_owner;
CREATE ROLE keycloak LOGIN PASSWORD '$KC_DB_SENHA';
CREATE DATABASE keycloak OWNER keycloak;
SQL
