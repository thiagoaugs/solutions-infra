# Roots + Swell em VMs (homologação e produção)

Substitui o Cloud Run. Lá a cobrança é por uso e não tem teto: em dez/2026, serviços presos num loop de reinício
custaram ~R$ 80 por dia com as apps "dormindo". Aqui cada ambiente é **uma VM de tamanho fixo** com `docker compose`:
se uma app cair ou entrar em loop, ela só reinicia dentro da VM e a conta não muda.

| | Homologação | Produção |
|---|---|---|
| Configuração | `vm/homologacao.env` | `vm/producao.env` |
| Projeto GCP | `solutions-homologacao` | `solutions-producao` |
| VM | `e2-micro` (1 GB + 2 GB de troca), **Free Tier** | `e2-medium` (4 GB + 2 GB de troca) |
| Região | `us-east1` (EUA; o Free Tier só existe lá) | `southamerica-east1` (São Paulo) |
| Disco | 30 GB padrão (Free Tier) | 20 GB balanceado (SSD) |
| Backup | — (dados de teste) | dump diário do banco + snapshot diário do disco (14 dias) |
| Publicação | push na `main` | tag de versão `v1.2.3` |
| Endereços | `roots.hml.DOMINIO`, `swell.hml.DOMINIO`, `auth.hml.DOMINIO` | `roots.DOMINIO`, `swell.DOMINIO`, `auth.DOMINIO` |
| Em cada produto | landing em `/`, app em `/app/`, API em `/api/` | idem |
| Custo/mês (aprox.) | **~US$ 3,6** (só o IP) | **~US$ 45** (VM ~37, disco ~3, snapshots ~1, IP ~3,6) |

Preços aproximados: confira na [calculadora](https://cloud.google.com/products/calculator). O GCP não tem teto de
gastos (orçamento só avisa): crie um em Faturamento → Orçamentos e alertas, com alertas em 50%, 90% e 100%.

## O que roda (nas duas VMs)

| Contêiner | O quê |
|---|---|
| `caddy` | entrada única, HTTPS automático (Let's Encrypt), roteia por endereço |
| `postgres` | PostgreSQL 16 com os bancos `roots`, `praia` e `keycloak` |
| `keycloak` | Keycloak único com os realms `roots` e `praia` (`vm/keycloak.Dockerfile`, a partir de `keycloak/realm-*.json`) |
| `roots-api`, `swell-api` | APIs Java (Dockerfile de cada repositório) |
| `roots-front`, `swell-front` | landing (pasta `landing/` do repositório do front) na raiz e telas Angular em `/app/` (`vm/front.Dockerfile`) |

O mesmo `vm/compose.yml` serve os dois ambientes. Na produção, `vm/compose.producao.yml` entra por cima: mais
memória, Java com o compilador completo, banco com mais cache. A homologação foi medida em ~910 MB no total
(Keycloak ~270 MB, cada API ~250 MB, Postgres ~75 MB): parte fica na troca, então o 1º acesso depois de um tempo
parado é lento. Para testes, é suficiente.

Os dois arquivos de realm usam as mesmas variáveis (`${REALM_URL_PUBLICA}`...). O `vm/keycloak.Dockerfile` troca
para `${ROOTS_REALM_...}` e `${SWELL_REALM_...}`, e o `compose.yml` preenche cada uma com o valor do seu produto.

Como a VM sabe quem ela é: o `vm.sh criar` grava nos **metadados da VM** o ambiente, os endereços, o projeto
Firebase e se tem backup. O `atualizar.sh` lê esses metadados a cada execução e ajusta o `vm/.env` da VM.

## Domínio (DNS)

`DOMINIO="flexsolutionsit.com.br"` nos dois `.env`. Vazio = endereços `sslip.io` pelo IP, sem DNS.
O domínio é registrado no Registro.br. Os registros são criados no painel de quem responde pelo DNS dele: o mais
simples é o **DNS gratuito do próprio Registro.br** (registro.br → domínio → DNS → "Utilizar os servidores DNS do
Registro.br" → Editar zona). Em dez/2026 o domínio apontava para `ns77`/`ns78.integrator.com.br`, que respondiam
"Server failed" (zona inexistente lá): nenhum endereço do domínio funcionava.

`bash vm/vm.sh <ambiente> dns` mostra o que criar, por exemplo:

```
roots.hml   A   <IP da homologação>        roots   A   <IP da produção>
swell.hml   A   <IP da homologação>        swell   A   <IP da produção>
auth.hml    A   <IP da homologação>        auth    A   <IP da produção>
```

O Caddy pede o certificado HTTPS sozinho assim que o DNS responder com o IP certo (alguns minutos a algumas horas,
conforme o TTL). Os IPs são fixos: o DNS não precisa mudar depois.

**O endereço do app do Swell (`https://swell.DOMINIO/app`) vai dentro dos QR Codes**: decida o da produção antes de
imprimi-los. Para trocar o domínio depois: edite o `.env`, `bash vm/vm.sh <ambiente> configurar` e publique o Keycloak de
novo (os endereços das telas ficam gravados nos realms só na 1ª importação; num realm já existente, ajuste os
*Redirect URIs* no console do Keycloak).

## Como as versões chegam nas VMs (CI/CD)

As VMs **não constroem nada**. O GitHub Actions de cada repositório faz:

```
push na main  → testes → build da imagem no runner → envio por SSH → VM de homologação
tag v1.2.3    → testes → build da imagem no runner → envio por SSH → VM de produção (imagem guardada como v1.2.3)
```

| Repositório | Publica | Workflow |
|---|---|---|
| `solutions-roots-api` / `solutions-praia-api` | `roots-api` / `swell-api` | `ci-cd.yml` |
| `solutions-roots-frontend` / `solutions-praia-frontend-` | `roots-front` / `swell-front` | `ci-cd.yml` |
| `solutions-infra` | `keycloak` + configuração (`compose.yml`, `Caddyfile`...) | `vm.yml` |

A produção usa a configuração da **última tag `v*` do solutions-infra** (a homologação, a da `main`): uma mudança
em `vm/` ou `keycloak/` só chega na produção quando o solutions-infra recebe uma tag.

O login no GCP é sem chave (Workload Identity Federation): na homologação só a `main`, na produção só as tags `v*`,
assumem a conta `vm-deployer` do ambiente, que só consegue ver a VM e entrar nela por SSH (OS Login).
Pull requests rodam só os testes.

Arquivos em `vm/`: `homologacao.env` e `producao.env` (configuração), `vm.sh` (comandos no Cloud Shell),
`publicar.sh` (roda no GitHub Actions), `compose.yml` e `compose.producao.yml`, `Caddyfile`, `keycloak.Dockerfile`,
`front.Dockerfile`, `inicializar.sh` (roda a cada boot: Docker, atualizações de segurança, troca, timer de backup),
`instalar.sh`, `atualizar.sh` e `backup.sh` (rodam na VM), `postgres-init/` (bancos e usuários na 1ª subida).

## Primeira vez (para cada ambiente)

1. **Projeto**: crie no console o projeto (`solutions-homologacao` / `solutions-producao`, ou mude `PROJETO` no `.env`)
   e vincule à conta de faturamento. Nada mais nele.
2. **Domínio**: preencha `DOMINIO` no `.env` do ambiente (e, na produção, `FIREBASE_PROJETO` se for usar o push do
   app Android) e faça commit.
3. No **Cloud Shell**:

   ```bash
   git clone https://github.com/thiagoaugs/solutions-infra.git && cd solutions-infra
   bash vm/vm.sh homologacao criar      # IP fixo, firewall, VM, backups, acesso do GitHub; mostra DNS e variáveis
   bash vm/vm.sh homologacao instalar   # pede o e-mail do admin, gera as senhas e sobe Caddy e Postgres
   ```

   (o mesmo com `producao`).
4. **DNS**: crie os registros A que o `criar` mostrou, no painel do DNS do domínio (ver "Domínio (DNS)").
5. **Variáveis no GitHub**, em cada um dos 5 repositórios (Settings → Secrets and variables → Actions → Variables):
   `VM_WIF_PROVIDER_HOMOLOGACAO`, `VM_DEPLOYER_SA_HOMOLOGACAO`, `VM_WIF_PROVIDER_PRODUCAO`, `VM_DEPLOYER_SA_PRODUCAO`
   e `DEPLOY_VM = true`. Para ver os valores de novo: `bash vm/vm.sh <ambiente> github`.
6. **Primeira publicação**: Keycloak primeiro (solutions-infra: push na `main` ou *Run workflow*; produção: tag
   `v*`), depois cada app (push na `main` / tag `v*`). Cada publicação sobe o seu contêiner.

A senha inicial dos usuários `master` (Roots) e `admin` (Swell), com troca obrigatória no 1º login:
`bash vm/vm.sh <ambiente> ssh` e `sudo grep _ADMIN_SENHA_INICIAL /opt/solutions/solutions-infra/vm/.env`.

### Push do app Android (produção)

Com `FIREBASE_PROJETO` preenchido, o `criar` dá à VM uma conta de serviço (`vm-push`) que só pode enviar push
nesse projeto Firebase (o do `google-services.json` do app). A API pega a credencial pelo servidor de metadados.
A conta de serviço só pode ser escolhida ao **criar** a VM: se decidir depois, é preciso parar a VM e trocar
(`gcloud compute instances set-service-account`). O Web Push (navegador) funciona sempre, sem Firebase.

## Dia a dia

Push na `main` e tags publicam sozinhos. No Cloud Shell:

```bash
bash vm/vm.sh producao status                  # VM, contêineres, versões guardadas, memória e endereços
bash vm/vm.sh producao logs swell-api
bash vm/vm.sh producao voltar roots-api v1.2.2 # volta uma app para uma versão anterior (guarda as 3 últimas)
bash vm/vm.sh producao backup                  # cópia do banco agora
bash vm/vm.sh producao atualizar               # reaplica configuração e imagens que já estão na VM
bash vm/vm.sh producao ssh
```

Senhas e chaves ficam só em `vm/.env` **na VM** (gerado pelo `instalar.sh`). Apagar esse arquivo = perder o acesso
aos bancos.

## Backup e restauração (produção)

- **Dump diário** do banco às 2h30 (`vm/backup.sh`, em `/opt/solutions/backups`, 7 dias na VM).
- **Snapshot diário** do disco inteiro às 3h, guardado por 14 dias (`SNAPSHOT_DIAS`), fora da VM. Ele leva os dumps
  junto. Mesmo se a VM for apagada, os snapshots ficam.

Restaurar um dump: `gunzip -c /opt/solutions/backups/bancos-AAAA-MM-DD_HHMM.sql.gz | sudo docker compose exec -T
postgres psql -U postgres` (na pasta `vm`). Perdeu a VM: crie um disco a partir do snapshot (console → Compute
Engine → Snapshots) e uma VM nova com ele.

Limites de uma VM só: deploy de uma API deixa ela fora do ar por ~30 s; se a VM cair, tudo cai junto até ela voltar
(o Compute Engine reinicia sozinho em falha de hardware). Atualizações de segurança do sistema são automáticas.

## Desligar de vez

`bash vm/vm.sh <ambiente> apagar` apaga VM (com os bancos), IP e firewall. Os snapshots ficam (apague no console).

## Cloud Run (antigo)

Os projetos antigos (`swell-homologacao`, `rootz-homologacao` e os de produção) estão com o faturamento desativado.
Os scripts de `gcp/` continuam no repositório, mas os workflows das apps não usam mais (nem a variável `DEPLOY_GCP`).
