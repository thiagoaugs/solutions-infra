# solutions-infra

Infraestrutura no Google Cloud do **Swell** (pedidos pelo QR Code nas barracas de praia), da **Roots** (app de boxes
de CrossFit) e do **Swell Go** (reservas de turismo multiempresa com Pix estático: passeios de barco, transfer, pousada, guia turístico e saque em dinheiro): as VMs de homologação e produção (docker compose), a imagem do Keycloak e o monitoramento. O código da
aplicação fica nos outros repositórios:

| Repositório | O que tem |
|---|---|
| `solutions-praia-api` | API Java do Swell (Spring Boot), vira a imagem `swell-api` |
| `solutions-praia-frontend` | Landing e telas Angular do Swell, vira a imagem `swell-front` |
| `solutions-roots-api` | API Java da Roots, vira a imagem `roots-api` |
| `solutions-roots-frontend` | Landing e telas Angular da Roots, vira a imagem `roots-front` |
| `solutions-swellgo-api` | API Java do Swell Go, vira a imagem `swellgo-api` |
| `solutions-swellgo-frontend` | Landing e telas Angular do Swell Go, vira a imagem `swellgo-front` |
| `solutions-pagamentos-api` | Pagamento online (cartão e Pix pelo Asaas, com split) de todos os produtos, vira a imagem `pagamentos-api` |
| `site-flexSolutions` | Site institucional da Flex (estático), na raiz do domínio de cada VM |
| **`solutions-infra`** (este) | como e onde tudo roda: VMs, ambientes, Keycloak, monitoramento |

## Ambientes

Roots, Swell e Swell Go rodam juntos (um PostgreSQL e um Keycloak) numa VM por ambiente, com docker compose e custo fixo:

- **homologação**: `e2-medium` nos EUA, Postgres num contêiner, publicada a cada push na `main` (~US$ 28/mês);
- **produção**: `e2-medium` em São Paulo com o banco no **Cloud SQL** (IP privado, backup diário e PITR), publicada
  por tag de versão `v1.2.3` (~US$ 75-80/mês).

O GitHub Actions de cada repositório constrói a imagem e envia para a VM (`vm/publicar.sh`). Passo a passo, domínio,
custos e backup: **[docs/deploy-vm.md](docs/deploy-vm.md)**.

```bash
bash vm/vm.sh homologacao criar && bash vm/vm.sh homologacao instalar   # 1ª vez, no Cloud Shell (idem producao)
```

Antes era Cloud Run, com um "despertador" que hibernava os ambientes fora do horário; foi trocado pelas VMs porque a
cobrança por uso não tinha teto, e os scripts saíram do repositório (estão no histórico do git, antes de dez/2026).

## Estrutura

```
vm/                           ambientes em uso: VMs com docker compose (ver docs/deploy-vm.md)
  homologacao.env, producao.env   configuração de cada VM (projeto, máquina, domínio, backup)
  vm.sh                       comandos no Cloud Shell: criar, dns, instalar, status, voltar, backup...
  publicar.sh                 roda no GitHub Actions: build da imagem, envio por SSH e subida
  compose.yml, compose.postgres.yml, compose.producao.yml, Caddyfile, keycloak.Dockerfile, front.Dockerfile, site.Dockerfile
  compose.monitoramento.yml, monitoramento/   Prometheus, Alertmanager (Telegram) e Grafana (ver docs/observabilidade.md)
  compose.logs.yml                            Loki + Alloy: logs no Grafana, só na produção
  inicializar.sh, instalar.sh, atualizar.sh, monitoramento.sh, bancos.sh, backup.sh   rodam na VM
keycloak/                     realms importados pelo Keycloak da VM (vm/keycloak.Dockerfile)
  realm-praia.json            realm do Swell (sem usuários de teste)
  realm-roots.json            realm da Roots (sem usuários de teste)
  realm-swellgo.json          realm do Swell Go (sem usuários de teste)
docs/
  deploy-vm.md                passo a passo das VMs, domínio, custos, backup
  observabilidade.md          métricas, logs, alertas e painéis
testes/                       verificação sem acessar o GCP (roda no CI: .github/workflows/verificar.yml)
  verificar.sh                sintaxe, ambientes, proteção do publicar.sh, realms do Keycloak
  monitoramento.sh            configurações do monitoramento com as ferramentas de cada peça (precisa de Docker)
```

## Uso rápido

No Cloud Shell (já tem o `gcloud`), dentro deste repositório:

```bash
bash vm/vm.sh producao status                 # VM, contêineres e endereços
bash vm/vm.sh homologacao logs roots-api      # log de um contêiner, ao vivo
bash vm/vm.sh producao voltar roots-api v1.2.2   # volta uma app para a versão anterior
```

Antes de abrir um PR aqui: `bash testes/verificar.sh && bash testes/monitoramento.sh`.

O desenvolvimento local (PostgreSQL e Keycloak no Docker) continua no repositório de cada API (`docker-compose.yml`).
Sem segredos aqui (o repositório é público): senhas e tokens ficam só no `vm/.env` de cada VM.
