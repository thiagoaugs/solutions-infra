#!/bin/sh
# Bancos e usuários das apps. Seguro rodar de novo (só cria o que falta). Roda em dois lugares:
#   homologação: pelo contêiner do PostgreSQL, na 1ª criação do volume (vm/compose.postgres.yml);
#   produção:    pelo vm/bancos.sh, num contêiner avulso conectado ao Cloud SQL (PGHOST, PGPASSWORD, PGSSLMODE).
# Senhas: variáveis de ambiente, vindas do vm/.env (só letras e números).
#   <app>_owner  dono do schema (Flyway). CREATEROLE: a migração cria o usuário da aplicação (<app>_app, sujeito ao RLS).
#   pagamentos   serviço de pagamento online (pagamentos_owner; o pagamentos_app é criado pela migração dele).
#   keycloak     banco do Keycloak único (realms roots, praia e swellgo).
# No Cloud SQL o usuário postgres não é superusuário: para criar um banco com outro dono, ele precisa ser membro
# desse dono (GRANT ... TO CURRENT_USER). No contêiner (superusuário) o GRANT não muda nada.
set -eu
psql -v ON_ERROR_STOP=1 --username "${POSTGRES_USER:-postgres}" --dbname postgres <<SQL
SELECT format('CREATE ROLE %I LOGIN CREATEROLE PASSWORD %L', 'roots_owner', '$ROOTS_OWNER_SENHA')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'roots_owner') \gexec
SELECT format('CREATE ROLE %I LOGIN CREATEROLE PASSWORD %L', 'praia_owner', '$SWELL_OWNER_SENHA')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'praia_owner') \gexec
SELECT format('CREATE ROLE %I LOGIN CREATEROLE PASSWORD %L', 'swellgo_owner', '$SWELLGO_OWNER_SENHA')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'swellgo_owner') \gexec
SELECT format('CREATE ROLE %I LOGIN CREATEROLE PASSWORD %L', 'pagamentos_owner', '$PAGAMENTOS_OWNER_SENHA')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pagamentos_owner') \gexec
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', 'keycloak', '$KC_DB_SENHA')
  WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'keycloak') \gexec
GRANT roots_owner, praia_owner, swellgo_owner, pagamentos_owner, keycloak TO CURRENT_USER;
SELECT 'CREATE DATABASE roots OWNER roots_owner' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'roots') \gexec
SELECT 'CREATE DATABASE praia OWNER praia_owner' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'praia') \gexec
SELECT 'CREATE DATABASE swellgo OWNER swellgo_owner' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'swellgo') \gexec
SELECT 'CREATE DATABASE pagamentos OWNER pagamentos_owner' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'pagamentos') \gexec
SELECT 'CREATE DATABASE keycloak OWNER keycloak' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'keycloak') \gexec
SQL
