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
| **`solutions-infra`** (este) | como e onde tudo roda: GCP, ambientes, Keycloak, hibernação |

## Ambientes

Para cada produto, dois projetos GCP, com a mesma arquitetura e os mesmos scripts:

- **homologação**: testes, publicada a cada push na `main` da API/frontend, hibernada até alguém acordar
  (≈ US$ 3–5/mês);
- **produção**: publicada por tag de versão (`v1.2.3`).

Passo a passo, custos, fluxo de publicação e segurança: **[docs/deploy-gcp.md](docs/deploy-gcp.md)**.

## Estrutura

```
gcp/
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
  deploy-gcp.md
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
