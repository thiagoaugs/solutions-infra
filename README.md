# solutions-infra

Infraestrutura no Google Cloud do **Swell** (pedidos pelo QR Code nas barracas de praia) e da **Roots** (app de boxes
de CrossFit): scripts, configuração dos ambientes e a imagem do Keycloak. Cada produto tem **projeto GCP próprio por
ambiente**, com os mesmos scripts e nada compartilhado (dados, custos e horários separados). O código da aplicação
fica nos outros repositórios:

| Repositório | O que tem |
|---|---|
| `solutions-praia-api` | API Java do Swell (Spring Boot), vira a imagem `swell-api` |
| `solutions-praia-frontend` | Telas Angular do Swell, no Firebase Hosting |
| `solutions-roots-api` | API Java da Roots, vira a imagem `roots-api` |
| `solutions-roots-frontend` | Telas Angular da Roots, no Firebase Hosting |
| `site-flexSolutions` | Site institucional da Flex (estático), na raiz do domínio de cada VM |
| **`solutions-infra`** (este) | como e onde tudo roda: GCP, ambientes, Keycloak, hibernação |

## Ambientes

Roots e Swell rodam juntos (um PostgreSQL e um Keycloak) numa VM por ambiente, com docker compose e custo fixo:

- **homologação**: `e2-small` nos EUA, Postgres num contêiner, publicada a cada push na `main` (~US$ 16/mês);
- **produção**: `e2-medium` em São Paulo com o banco no **Cloud SQL** (IP privado, backup diário e PITR), publicada
  por tag de versão `v1.2.3` (~US$ 75-80/mês).

O GitHub Actions de cada repositório constrói a imagem e envia para a VM (`vm/publicar.sh`). Passo a passo, domínio,
custos e backup: **[docs/deploy-vm.md](docs/deploy-vm.md)**.

```bash
bash vm/vm.sh homologacao criar && bash vm/vm.sh homologacao instalar   # 1ª vez, no Cloud Shell (idem producao)
```

Os scripts de Cloud Run em `gcp/` ([docs/deploy-gcp.md](docs/deploy-gcp.md)) ficaram fora de uso: a cobrança por
uso, sem teto, foi o motivo da troca.

## Estrutura

```
vm/                           ambientes em uso: VMs com docker compose (ver docs/deploy-vm.md)
  homologacao.env, producao.env   configuração de cada VM (projeto, máquina, domínio, backup)
  vm.sh                       comandos no Cloud Shell: criar, dns, instalar, status, voltar, backup...
  publicar.sh                 roda no GitHub Actions: build da imagem, envio por SSH e subida
  compose.yml, compose.postgres.yml, compose.producao.yml, Caddyfile, keycloak.Dockerfile, front.Dockerfile, site.Dockerfile
  compose.monitoramento.yml, monitoramento/   Prometheus, Loki, Alertmanager (Telegram) e Grafana (ver docs/observabilidade.md)
  inicializar.sh, instalar.sh, atualizar.sh, monitoramento.sh, bancos.sh, backup.sh   rodam na VM
gcp/                          Cloud Run (fora de uso)
  ambientes/<produto>-<ambiente>.env   configuração de cada projeto (swell|roots × homologacao|producao)
  ambiente.sh                 carrega produto e ambiente (obrigatórios; produção pede confirmação no terminal)
  setup.sh                    cria a infraestrutura de um produto num ambiente (seguro rodar de novo)
  deploy.sh                   publica API, Keycloak e despertador do produto (código da API em
                              ../solutions-praia-api ou ../solutions-roots-api)
  servicos/swell-api.yaml     Cloud Run da API do Swell
  servicos/roots-api.yaml     Cloud Run da API da Roots
  servicos/keycloak.yaml      Cloud Run do Keycloak (um por produto)
  despertador/                Cloud Run Job que liga/hiberna o projeto fora do horário
  despertador.ps1             atalho no Windows: acordar/hibernar/status
  despertador-cli.sh          o mesmo no Cloud Shell/Linux
keycloak/
  Dockerfile                  Keycloak de produção; a imagem de cada produto leva só o realm dele
  realm-praia.json            realm do Swell (sem usuários de teste)
  realm-roots.json            realm da Roots (sem usuários de teste)
docs/
  deploy-vm.md
  deploy-gcp.md
  observabilidade.md          métricas, logs, alertas e painéis
```

## Uso rápido

Com os repositórios lado a lado (`solutions-infra`, `solutions-praia-api` e `solutions-roots-api` na mesma pasta):

```powershell
.\gcp\despertador.ps1 swell homologacao acordar      # liga a homologação do Swell por 2h para testar
.\gcp\despertador.ps1 roots producao status
```

```bash
bash gcp/setup.sh roots homologacao     # 1ª vez (repositórios do GitHub em REPOS_GITHUB no .env)
bash gcp/deploy.sh roots homologacao    # deploy à mão
```

O desenvolvimento local (PostgreSQL e Keycloak no Docker) continua no repositório de cada API (`docker-compose.yml`).
Sem segredos aqui: todos ficam no Secret Manager de cada projeto.
