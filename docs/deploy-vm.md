# Roots + Swell + Swell Go em VMs (homologação e produção)

Substitui o Cloud Run. Lá a cobrança é por uso e não tem teto: em dez/2026, serviços presos num loop de reinício
custaram ~R$ 80 por dia com as apps "dormindo". Aqui cada ambiente é **uma VM de tamanho fixo** com `docker compose`:
se uma app cair ou entrar em loop, ela só reinicia dentro da VM e a conta não muda.

| | Homologação | Produção |
|---|---|---|
| Configuração | `vm/homologacao.env` | `vm/producao.env` |
| Projeto GCP | `solutions-homologacao` | `solutions-producao` |
| VM | `e2-medium` (4 GB + 2 GB de troca) | `e2-medium` (4 GB + 2 GB de troca) |
| Região | `us-east1` (EUA; o disco fica no Free Tier) | `southamerica-east1` (São Paulo) |
| Disco | 30 GB padrão (Free Tier) | 20 GB balanceado (SSD) |
| Banco | PostgreSQL num contêiner da VM | **Cloud SQL** `solutions-producao-db` (PostgreSQL 16, `db-g1-small`, IP privado) |
| Backup | — (dados de teste) | Cloud SQL: backup diário (14 dias) + recuperação até um instante (7 dias); snapshot diário do disco da VM (14 dias) |
| Publicação | push na `main` | tag de versão `v1.2.3` |
| Endereços | `roots.hml.DOMINIO`, `swell.hml.DOMINIO`, `swellgo.hml.DOMINIO`, `auth.hml.DOMINIO` e o site da Flex em `hml.DOMINIO` | `roots.DOMINIO`, `swell.DOMINIO`, `swellgo.DOMINIO`, `auth.DOMINIO` e o site da Flex em `DOMINIO` |
| Em cada produto | landing em `/`, app em `/app/`, API em `/api/` | idem |
| Custo/mês (aprox.) | **~US$ 28** (VM ~24, IP ~3,6) | **~US$ 75-80** (VM ~37, disco ~3, snapshots ~1, IP ~3,6, Cloud SQL ~30-35) |

Preços aproximados: confira na [calculadora](https://cloud.google.com/products/calculator). O GCP não tem teto de
gastos (orçamento só avisa): crie um em Faturamento → Orçamentos e alertas, com alertas em 50%, 90% e 100%.

## O que roda (nas duas VMs)

| Contêiner | O quê |
|---|---|
| `caddy` | entrada única, HTTPS automático (Let's Encrypt), roteia por endereço |
| `postgres` | **só na homologação**: PostgreSQL 16 com os bancos `roots`, `praia`, `swellgo` e `keycloak` (`vm/compose.postgres.yml`). Na produção esses bancos ficam no Cloud SQL |
| `keycloak` | Keycloak único com os realms `roots`, `praia` e `swellgo` (`vm/keycloak.Dockerfile`, a partir de `keycloak/realm-*.json`) |
| `roots-api`, `swell-api`, `swellgo-api` | APIs Java (Dockerfile de cada repositório) |
| `pagamentos-api` | pagamento online dos produtos (cartão à vista e Pix pelo **Asaas**, com split da taxa), banco `pagamentos`. Só a rede interna fala com ele; o Caddy publica **apenas** o webhook do Asaas, em `https://hml.DOMINIO/api/webhooks/asaas` / `https://DOMINIO/api/webhooks/asaas`. Asaas **sandbox** fora da produção. Ver [Pagamentos](#pagamentos-pagamentos-api) |
| `roots-front`, `swell-front`, `swellgo-front` | landing (pasta `landing/` do repositório do front; sem ela, a raiz só redireciona para `/app/`) na raiz e telas Angular em `/app/` (`vm/front.Dockerfile`) |
| `painel` | **Dozzle**: lista dos contêineres, logs ao vivo com busca, CPU e memória, em `painel.hml.DOMINIO`, com login (só visualização). **Só na homologação** |
| `flex-site` | site institucional da Flex (repositório `site-flexSolutions`, estático, `vm/site.Dockerfile`) na raiz do domínio do ambiente |
| `prometheus`, `alertmanager`, `grafana` + coletores | **observabilidade**: métricas, logs (Loki, só na produção: `vm/compose.logs.yml`), alertas no Telegram e painéis em `monitor.DOMINIO` / `monitor.hml.DOMINIO` (`vm/compose.monitoramento.yml`). Na homologação, só com 4 GB ou mais. Ver [observabilidade.md](observabilidade.md) |

O mesmo `vm/compose.yml` serve os dois ambientes, com o endereço do banco em `DB_HOST`. O `atualizar.sh` escolhe o
que entra por cima: na homologação, `vm/compose.postgres.yml` (o contêiner `postgres`); na produção,
`vm/compose.producao.yml` (mais memória, Java com o compilador completo) e o banco no Cloud SQL. A homologação foi medida em ~910 MB no total
com Roots e Swell (Keycloak ~270 MB, cada API ~250 MB, Postgres ~75 MB); com o Swell Go, ~1,2 GB (estimado). Na
`e2-micro` do Free Tier (1 GB) parte ficava na troca e tudo ficava lento (27 s no 1º login, estourando o prazo das
telas). Na `e2-small` (2 GB) as apps cabiam sozinhas, mas não junto do monitoramento (~1,28 GB: troca e a roots-api
congelando); com o Swell Go ela já chegaria a esse patamar só com as apps. Por isso a homologação é `e2-medium`, com
o monitoramento ligado (o `atualizar.sh` só liga se a VM tiver 4 GB ou mais; ver
[observabilidade.md](observabilidade.md#custo-de-recursos)).

### Homologação que já existia como `e2-small`

O `vm.sh criar` só vale para VMs novas. Numa que já existe, no Cloud Shell (fica ~1-2 min fora do ar; IP fixo, disco e
dados ficam):

```bash
gcloud compute instances stop solutions-homologacao --zone us-east1-b --project solutions-homologacao
gcloud compute instances set-machine-type solutions-homologacao --zone us-east1-b --project solutions-homologacao --machine-type e2-medium
gcloud compute instances start solutions-homologacao --zone us-east1-b --project solutions-homologacao
bash vm/vm.sh homologacao dns         # crie o registro monitor.hml (Grafana)
bash vm/vm.sh homologacao atualizar   # liga o monitoramento (gera GRAFANA_SENHA no vm/.env)
```

Alertas no Telegram da homologação: ponha `TELEGRAM_BOT_TOKEN`/`TELEGRAM_CHAT_ID` no `vm/.env` dela (ver
[observabilidade.md](observabilidade.md#primeira-vez-em-cada-ambiente)); sem eles, os alertas ficam só no Grafana.

Os arquivos de realm usam as mesmas variáveis (`${REALM_URL_PUBLICA}`...). O `vm/keycloak.Dockerfile` troca
para `${ROOTS_REALM_...}`, `${SWELL_REALM_...}` e `${SWELLGO_REALM_...}`, e o `compose.yml` preenche cada uma com o valor do seu produto.

Como a VM sabe quem ela é: o `vm.sh criar` grava nos **metadados da VM** o ambiente, os endereços, o projeto
Firebase, se tem backup e o IP privado do Cloud SQL (`solutions-db-host`, vazio na homologação). O `atualizar.sh` lê
esses metadados a cada execução e ajusta o `vm/.env` da VM.

### Banco da produção (Cloud SQL)

Uma instância `CLOUDSQL_INSTANCIA` (`vm/producao.env`) no **mesmo projeto e região da VM**, só com **IP privado** na
rede `default` (acesso a serviços privados do Google, por peering). A VM conecta direto, com SSL
(`?sslmode=require`), sem IP público nem Cloud SQL Auth Proxy. Ela tem os mesmos bancos e usuários da homologação
(`roots`/`roots_owner`, `praia`/`praia_owner`, `swellgo`/`swellgo_owner`, `keycloak`/`keycloak`), criados pelo mesmo `postgres-init/01-bancos.sh`,
que o `vm/bancos.sh` roda num contêiner avulso. As senhas continuam só no `vm/.env` da VM. O `vm.sh producao instalar`
troca a senha do usuário `postgres` do Cloud SQL pela `PG_SENHA` desse arquivo.

`max_connections=100`: Keycloak (20) + cada API (10, Hikari) + Flyway. Com proteção contra exclusão: nem o
`vm.sh apagar` apaga o banco. Tamanho maior: mude `CLOUDSQL_TIER` e rode
`gcloud sql instances patch solutions-producao-db --tier=<novo> --project solutions-producao` (reinicia o banco).

### Várias cópias da swellgo-api

A `swellgo-api` pode rodar em mais de uma cópia na mesma VM; sem configurar nada, roda uma. Para mudar, na VM (como root):

```bash
cd /opt/solutions/solutions-infra/vm
sed -i '/^SWELLGO_API_COPIAS=/d' .env && echo 'SWELLGO_API_COPIAS=2' >> .env
bash atualizar.sh swellgo-api
```

O valor fica no `.env` e vale nas próximas publicações. O Caddy e o Prometheus acham as cópias sozinhos. Voltar: `1`.

- **Antes**: a versão publicada da API precisa ter a migração V21 (sem ela, lembretes podem sair repetidos e o limite
  de tentativas de cartão vale por cópia).
- **Memória**: cada cópia usa ~250 MB na homologação; na produção o teto é 768 MB por cópia. Na e2-medium (4 GB) os
  tetos já somam ~3,6 GB: confira a memória livre no Grafana e, se preciso, aumente a máquina antes.
- **CPU**: as cópias dividem os mesmos 2 vCPUs da VM. Se a CPU já está no limite, o que resolve é uma máquina maior.
- **Banco**: cada cópia abre até 5 conexões, das 100 do Cloud SQL.
- **Publicação**: todas as cópias são trocadas juntas, então a API ainda fica fora do ar enquanto a nova versão sobe.

## Domínio (DNS)

`DOMINIO="flexsolutionsit.com.br"` nos dois `.env`. Vazio = endereços `sslip.io` pelo IP, sem DNS.
O domínio é registrado no Registro.br. Os registros são criados no painel de quem responde pelo DNS dele: o mais
simples é o **DNS gratuito do próprio Registro.br** (registro.br → domínio → DNS → "Utilizar os servidores DNS do
Registro.br" → Editar zona). Em dez/2026 o domínio apontava para `ns77`/`ns78.integrator.com.br`, que respondiam
"Server failed" (zona inexistente lá): nenhum endereço do domínio funcionava.

`bash vm/vm.sh <ambiente> dns` mostra o que criar, por exemplo:

```
hml         A   <IP da homologação>        @       A   <IP da produção>      (site da Flex)
roots.hml   A   <IP da homologação>        roots   A   <IP da produção>
swell.hml   A   <IP da homologação>        swell   A   <IP da produção>
swellgo.hml A   <IP da homologação>        swellgo A   <IP da produção>
auth.hml    A   <IP da homologação>        auth    A   <IP da produção>
monitor.hml A   <IP da homologação>        monitor A   <IP da produção>      (Grafana)
painel.hml  A   <IP da homologação>        (painel: só na homologação)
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
| `solutions-roots-frontend` / `solutions-praia-frontend` | `roots-front` / `swell-front` | `ci-cd.yml` |
| `solutions-swellgo-api` / `solutions-swellgo-frontend` | `swellgo-api` / `swellgo-front` | `ci-cd.yml` |
| `solutions-pagamentos-api` | `pagamentos-api` | `ci-cd.yml` |
| `site-flexSolutions` | `flex-site` | `ci-cd.yml` |
| `solutions-infra` | `keycloak` + configuração (`compose.yml`, `Caddyfile`...) | `vm.yml` |

A produção usa a configuração da **última tag `v*` do solutions-infra** (a homologação, a da `main`): uma mudança
em `vm/` ou `keycloak/` só chega na produção quando o solutions-infra recebe uma tag.

O login no GCP é sem chave (Workload Identity Federation): na homologação só a `main`, na produção só as tags `v*`,
assumem a conta `vm-deployer` do ambiente, que só consegue ver a VM e entrar nela por SSH (OS Login).
Pull requests rodam só os testes.

Se o SSH falhar, o `publicar.sh` tenta a conexão e o envio da imagem até 4 vezes (esperas de 15, 30 e 60 s). A subida do
serviço na VM roda uma vez só. Falhou nas 4: o motivo está logo acima do erro no log; a versão anterior continua no ar.

Arquivos em `vm/`: `homologacao.env` e `producao.env` (configuração), `vm.sh` (comandos no Cloud Shell),
`publicar.sh` (roda no GitHub Actions), `compose.yml`, `compose.postgres.yml` e `compose.producao.yml`, `Caddyfile`,
`keycloak.Dockerfile`, `front.Dockerfile`, `inicializar.sh` (roda a cada boot: Docker, atualizações de segurança,
troca, timer de backup), `instalar.sh`, `atualizar.sh`, `bancos.sh` e `backup.sh` (rodam na VM), `postgres-init/`
(bancos e usuários: na 1ª subida do contêiner, ou no Cloud SQL pelo `bancos.sh`).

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

   (o mesmo com `producao`; lá o `criar` também cria o Cloud SQL, o que leva ~10 min, e o `instalar` cria os
   bancos e usuários nele).
4. **DNS**: crie os registros A que o `criar` mostrou, no painel do DNS do domínio (ver "Domínio (DNS)").
5. **Variáveis no GitHub**, em cada um dos 5 repositórios (Settings → Secrets and variables → Actions → Variables):
   `VM_WIF_PROVIDER_HOMOLOGACAO`, `VM_DEPLOYER_SA_HOMOLOGACAO`, `VM_WIF_PROVIDER_PRODUCAO`, `VM_DEPLOYER_SA_PRODUCAO`
   e `DEPLOY_VM = true`. Para ver os valores de novo: `bash vm/vm.sh <ambiente> github`.
6. **Primeira publicação**: Keycloak primeiro (solutions-infra: push na `main` ou *Run workflow*; produção: tag
   `v*`), depois cada app (push na `main` / tag `v*`). Cada publicação sobe o seu contêiner.

A senha inicial dos usuários `master` (Roots e Swell Go) e `admin` (Swell), com troca obrigatória no 1º login:
`bash vm/vm.sh <ambiente> ssh` e `sudo grep _ADMIN_SENHA_INICIAL /opt/solutions/solutions-infra/vm/.env`.

### Swell Go numa VM que já existia

O Swell Go chegou depois das VMs instaladas. Em cada ambiente, depois que esta mudança do solutions-infra estiver
na VM (homologação: push na `main`; produção: tag `v*`):

1. DNS: crie `swellgo.hml` / `swellgo` (tipo A, mesmo IP; `bash vm/vm.sh <ambiente> dns`).
2. `bash vm/vm.sh <ambiente> configurar`: grava o endereço `solutions-host-swellgo` nos metadados da VM.
3. `bash vm/vm.sh <ambiente> instalar`: acrescenta ao `vm/.env` só as senhas `SWELLGO_*` que faltam e cria o banco
   `swellgo` e o usuário `swellgo_owner` (homologação: no contêiner `postgres`; produção: `vm/bancos.sh` no Cloud SQL).
   O `swellgo_app` (sem privilégio de dono, sujeito ao RLS) é criado pela migração da API, como nas outras apps.
4. Publique o Keycloak de novo (solutions-infra): o realm `swellgo` é importado na subida, porque ainda não existe.
5. Nos repositórios `solutions-swellgo-api` e `solutions-swellgo-frontend`, as variáveis `DEPLOY_VM`,
   `VM_WIF_PROVIDER_*` e `VM_DEPLOYER_SA_*` (`bash vm/vm.sh <ambiente> github`, que também libera os dois
   repositórios na conta de deploy), e então push na `main` / tag `v*`.
6. Confira: página inicial em `https://hml.swellgo.com.br/`, página de vendas em `/landing/`, app em `/app/` e o portal turístico Itacaré em
   `/itacare/` (pasta `landing/itacare` do front), que faz os pedidos do turista pela API pública do
   Swell Go. (Antes do domínio próprio, ver abaixo, era `swellgo.hml.DOMINIO`.)

### Swell Go no domínio próprio (swellgo.com.br)

`DOMINIO_SWELLGO` no `<ambiente>.env` põe o Swell Go em `swellgo.com.br` (produção) e `hml.swellgo.com.br`
(homologação): `/` página inicial (destino pela localização e minhas reservas), `/landing/` página de vendas, `/app/` app e `/itacare/` portal. O
endereço antigo (`swellgo.DOMINIO` / `swellgo.hml.DOMINIO`) e, na produção, o `www.swellgo.com.br` redirecionam com o
mesmo caminho (`caddy-ativos/swellgo-antigos.caddy`, gerado pelo `vm/atualizar.sh`). Para ligar, em cada ambiente:

1. DNS de `swellgo.com.br`: `@` (produção) / `hml` (homologação) e `www` (produção), tipo A, IP da VM
   (`bash vm/vm.sh <ambiente> dns`). Mantenha os registros `swellgo` / `swellgo.hml` do DOMINIO (redirecionamento).
2. `bash vm/vm.sh <ambiente> configurar`: grava os novos endereços nos metadados da VM e aplica.
3. Keycloak, realm `swellgo` (já existe, então o realm não é reimportado): no console, client `swellgo-web`, acrescente
   `https://swellgo.com.br/*` (ou `https://hml.swellgo.com.br/*`) em *Valid redirect URIs* e o endereço em
   *Web origins*. A API já usa o novo endereço (`SWELLGO_URL_APP`) depois do passo 2.
4. Publique o front (push na `main` / tag `v*`): a imagem nova traz `/landing/` e `/itacare/`.

### Pagamentos (pagamentos-api)

Serviço de pagamento online (repositório `solutions-pagamentos-api`), por enquanto usado pelo Swell Go. Em cada
ambiente, depois que esta mudança do solutions-infra estiver na VM (homologação: push na `main`; produção: tag `v*`):

1. **Segredos e banco: automáticos.** O `atualizar.sh` gera no `vm/.env` o que falta (`PAGAMENTOS_*_SENHA`,
   `PAGAMENTOS_CHAVE_CIFRA`, `PAGAMENTOS_HMAC_*`, `ASAAS_WEBHOOK_TOKEN`) e, na homologação, cria o banco
   `pagamentos` e o usuário `pagamentos_owner` no contêiner `postgres` (o `pagamentos_app` é criado pela migração da
   API). Na produção (Cloud SQL), rode `bash vm/vm.sh producao instalar`, que cria o banco pelo `vm/bancos.sh`.
   **A `PAGAMENTOS_CHAVE_CIFRA` nunca pode mudar nem se perder**: ela decifra as chaves das subcontas guardadas no
   banco (o snapshot do disco da produção guarda o `.env`).
2. **Conta Asaas da plataforma**: `bash vm/vm.sh <ambiente> asaas` pede a chave de API (`$aact_...`, sem aparecer na
   tela) e o `walletId` e reinicia o pagamentos-api. Homologação: conta do **sandbox**; produção: conta de produção.
   O `atualizar.sh` escolhe o endereço do Asaas pelo ambiente (`ASAAS_URL`).
3. **GitHub**: `bash vm/vm.sh <ambiente> github` (libera o repositório novo na conta de deploy) e as variáveis
   `DEPLOY_VM`, `VM_WIF_PROVIDER_*`, `VM_DEPLOYER_SA_*` no `solutions-pagamentos-api`; então push na `main` / tag `v*`.
4. **Swell Go**: a `swellgo-api` já recebe `PAGAMENTOS_URL`, `PAGAMENTOS_HMAC_SWELLGO` e `SWELLGO_URL_APP` do
   `compose.yml`. Publique o pagamentos-api **antes** da versão da `swellgo-api` com o pagamento online.
5. **Webhook**: cada subconta é criada já com o webhook apontando para `https://<raiz do ambiente>/api/webhooks/asaas`
   (com o `ASAAS_WEBHOOK_TOKEN`): nada a configurar no painel do Asaas.
6. **Só no sandbox**: ninguém analisa as subcontas. Depois que a empresa pedir o pagamento online no painel,
   `bash vm/vm.sh homologacao aprovar-subconta <id da empresa>` e, no painel, "Conferir agora".

Pagador estrangeiro sem CPF: ligado na homologação (o sandbox aceita); na produção, `ASAAS_PAGADOR_ESTRANGEIRO=true` no
`vm/.env` só depois que o Asaas habilitar o recurso na conta. Métricas: job `apis` do Prometheus.

### Push do app Android (produção)

Com `FIREBASE_PROJETO` preenchido, o `criar` dá à VM uma conta de serviço (`vm-push`) que só pode enviar push
nesse projeto Firebase (o do `google-services.json` do app). A API pega a credencial pelo servidor de metadados.
A conta de serviço só pode ser escolhida ao **criar** a VM: se decidir depois, é preciso parar a VM e trocar
(`gcloud compute instances set-service-account`). O Web Push (navegador) funciona sempre, sem Firebase.

### Fotos do Swell Go (Cloud Storage)

As fotos dos cadastros (empresa, passeios, barcos e veículos, quartos e equipe) ficam num bucket do Cloud Storage, na
mesma região da VM (`FOTOS_BUCKET` no `<ambiente>.env`). O navegador reduz a foto antes de enviar (JPEG até 2000 px e
uma miniatura até 640 px); a swellgo-api confere e grava no bucket; o cliente baixa direto de
`https://storage.googleapis.com/<bucket>/...`, sem passar pela VM. Cada foto nova tem um nome novo, com cache de um ano.

```bash
bash vm/vm.sh homologacao fotos
```

O comando cria o bucket com leitura pública, dá à conta de serviço da VM permissão só nele (`roles/storage.objectUser`),
grava o nome do bucket nos metadados e reinicia a swellgo-api com `SWELLGO_FOTOS_BUCKET`. A API pega o token pelo
servidor de metadados: nenhuma chave fica na VM. **VM sem conta de serviço** (sem Firebase, o caso de hoje): o comando
cria a `vm-fotos` e precisa **desligar a VM por alguns minutos** para trocá-la; ele pede confirmação antes. Na produção,
rode num horário de pouco movimento.

Até rodar o comando, o painel mostra que o envio de fotos ainda não está ligado (o resto funciona normalmente).

Custo (preços de tabela do Cloud Storage, confira na calculadora): armazenamento Standard por GB/mês (centavos para
milhares de fotos), operações (US$ 0,005 por mil envios) e, o que mais pesa, o tráfego de saída para a internet
(~US$ 0,12/GiB). A homologação em `us-east1` entra na cota grátis (5 GB e 100 GB de saída por mês).

Uma CDN (Cloud CDN) exige um balanceador de carga com custo fixo: só vale com muito tráfego. O banco guarda
só o nome do arquivo: para trocar a origem das fotos, basta a API passar a montar outro endereço.

### Tradução dos cadastros do Swell Go (Google Cloud Translation)

A swellgo-api traduz os cadastros para inglês e espanhol (`docs/traducao-automatica.md` no repositório dela).

```bash
bash vm/vm.sh homologacao traducao
```

O comando ativa a API de tradução, dá à conta de serviço da VM só a permissão de traduzir (`roles/cloudtranslate.user`),
grava o projeto e o limite nos metadados e reinicia a swellgo-api. **VM sem conta de serviço**: vale o mesmo das fotos,
a VM desliga por alguns minutos, com confirmação.

Para ficar na cota gratuita (500 mil caracteres por mês, somando os dois projetos) há dois limites, no `<ambiente>.env`:
`TRADUCAO_LIMITE_MENSAL`, respeitado pela API, e `TRADUCAO_LIMITE_DIARIO`, que **você ajusta no console do Google**
(o padrão lá é ilimitado). O comando mostra o endereço e só continua depois da confirmação. Crie também um alerta de
orçamento no faturamento.

Para desligar: `gcloud services disable translate.googleapis.com --project <projeto>` e
`bash vm/vm.sh <ambiente> configurar`. O que já foi traduzido continua aparecendo.

## Dia a dia

Push na `main` e tags publicam sozinhos. No Cloud Shell:

```bash
bash vm/vm.sh producao status                  # VM, contêineres, versões guardadas, memória e endereços
bash vm/vm.sh producao logs swell-api
bash vm/vm.sh producao voltar roots-api v1.2.2 # volta uma app para uma versão anterior (guarda as 3 últimas)
bash vm/vm.sh producao backup                  # backup do Cloud SQL agora
bash vm/vm.sh producao atualizar               # reaplica configuração e imagens que já estão na VM
bash vm/vm.sh producao ssh
```

**Painel (contêineres e logs, só na homologação)**: `https://painel.hml.DOMINIO`, usuário `admin`, senha em
`PAINEL_SENHA` (`bash vm/vm.sh <ambiente> ssh` e `sudo grep PAINEL_SENHA /opt/solutions/solutions-infra/vm/.env`). Na produção ele não sobe e o endereço nem existe
(os logs de lá têm dados de clientes): use `vm.sh producao logs <serviço>` ou `ssh`.
O `atualizar.sh` gera a senha e o login (`vm/painel/users.yml`) na primeira vez; sem esse arquivo o painel não sobe.
Trocar a senha: apague `vm/painel/users.yml` e a linha `PAINEL_SENHA` do `.env` e rode `bash vm/vm.sh homologacao atualizar`.
O painel só olha (sem ações nem terminal nos contêineres).

Senhas e chaves ficam só em `vm/.env` **na VM** (gerado pelo `instalar.sh`). Apagar esse arquivo = perder o acesso
aos bancos (na produção, dá para trocar as senhas no Cloud SQL pelo console e regravar o `.env`).

## Backup e restauração (produção)

- **Cloud SQL**: backup automático diário às 2h30 (Brasília), guardado por 14 dias (`CLOUDSQL_BACKUP_DIAS`), e
  recuperação até um instante qualquer dos últimos 7 dias. Fica fora da VM.
- **Snapshot diário** do disco da VM às 3h, guardado por 14 dias (`SNAPSHOT_DIAS`): configuração, `vm/.env` (senhas),
  certificados e imagens. Mesmo se a VM for apagada, os snapshots ficam.

Restaurar o banco: console → SQL → `solutions-producao-db` → Backups → Restaurar (sobrescreve a instância), ou
`gcloud sql backups restore <id> --restore-instance=solutions-producao-db --project solutions-producao`. Para voltar
a um instante (PITR), o Cloud SQL cria uma instância nova (clone): aponte a VM para ela (`CLOUDSQL_INSTANCIA` e
`vm.sh producao configurar`). Perdeu a VM: crie um disco a partir do snapshot (console → Compute Engine →
Snapshots) e uma VM nova com ele; o banco não é afetado.

### Produção que já rodava com o PostgreSQL no contêiner

Se a VM de produção já tem dados no contêiner `postgres`, migre **antes** de publicar uma tag do solutions-infra
com esta mudança (a VM só pega a configuração nova com a tag):

```bash
bash vm/vm.sh producao criar      # cria o Cloud SQL e grava o IP dele na VM (a VM continua no contêiner)
bash vm/vm.sh producao ssh
#   na VM, em /opt/solutions/solutions-infra/vm: para as apps e copia os 3 bancos
sudo docker compose stop keycloak roots-api swell-api
sudo docker compose exec -T postgres pg_dumpall -U postgres --roles-only | grep -v -E '^(CREATE|ALTER) ROLE postgres' > /tmp/papeis.sql
for b in roots praia keycloak; do sudo docker compose exec -T postgres pg_dump -U postgres -Fc "$b" > /tmp/$b.dump; done
```

Depois publique a tag do solutions-infra e rode `bash vm/vm.sh producao instalar` (cria bancos e usuários vazios no
Cloud SQL). Restaure com `pg_restore --clean --if-exists --no-owner --role=<app>_owner -d <banco>` num contêiner
`postgres:16-alpine` apontado para o IP do Cloud SQL (o usuário `roots_app`/`praia_app` é recriado pela API na
subida). Confira as apps e só então apague o volume antigo: `sudo docker volume rm solutions_postgres-dados`.

Limites de uma VM só: deploy de uma API deixa ela fora do ar por ~30 s; se a VM cair, tudo cai junto até ela voltar
(o Compute Engine reinicia sozinho em falha de hardware). Atualizações de segurança do sistema são automáticas.

## Desligar de vez

`bash vm/vm.sh <ambiente> apagar` apaga VM, IP e firewall (na homologação, o banco vai junto). Os snapshots e o
Cloud SQL da produção ficam: o banco tem proteção contra exclusão (tire no console e apague, se for o caso).

## Cloud Run (antigo)

Os projetos antigos (`swell-homologacao` e `rootz-homologacao`; os de produção nunca foram criados) estão com o
faturamento desativado. Os scripts do Cloud Run e o despertador (hibernação) saíram do repositório em dez/2026: estão
no histórico do git, se um dia precisar consultar.
