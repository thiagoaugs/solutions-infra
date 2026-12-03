# Deploy no Google Cloud (GCP)

## Produtos e ambientes: um projeto GCP para cada

Os scripts deste repositório publicam dois produtos, cada um com **projeto GCP próprio por ambiente**. Nada é
compartilhado entre eles: dados, senhas, permissões, custos e **horários de funcionamento** são separados.

| | **Swell** (barracas de praia) | **Roots** (boxes de CrossFit) |
|---|---|---|
| Repositórios | `solutions-praia-api`, `solutions-praia-frontend` | `solutions-roots-api`, `solutions-roots-frontend` |
| Configuração | `gcp/ambientes/swell-homologacao.env`, `swell-producao.env` | `gcp/ambientes/roots-homologacao.env`, `roots-producao.env` |
| Projetos GCP (ex.) | `swell-homologacao`, `swell-producao` | `roots-homologacao`, `roots-producao` |
| Recursos no GCP | `swell-db`, `swell-keycloak`, `swell-api`, `swell-despertador`... | `roots-db`, `roots-keycloak`, `roots-api`, `roots-despertador`... |
| Nome dentro da aplicação (`APP`) | `praia`: banco `praia`, usuários `praia_owner/praia_app`, realm `praia` | `roots`: banco `roots`, usuários `roots_owner/roots_app`, realm `roots` |
| Horário da produção | 7h–20h (barracas abrem 8h–18h) | 5h–23h (aulas cedo, check-in à noite) |

Os recursos no GCP levam o nome do produto. Dentro do código do Swell o nome continua `praia` (banco, realm,
variáveis `PRAIA_*`, pacote do app Android): trocar isso mexeria na aplicação sem ganho para quem usa.

Todos os comandos recebem **produto e ambiente**, nessa ordem e sem valor padrão:

```bash
bash gcp/setup.sh  roots homologacao
bash gcp/deploy.sh swell producao
bash gcp/despertador-cli.sh roots homologacao acordar 2
```
```powershell
.\gcp\despertador.ps1 swell homologacao acordar
```

## Ambientes: homologação e produção

Cada produto tem **dois projetos GCP**, com a **mesma arquitetura** e os **mesmos scripts**. Só a configuração muda.

| | **Homologação** (testes) | **Produção** |
|---|---|---|
| Para que serve | testar cada mudança como se fosse a produção | o sistema que os clientes usam |
| Quando é publicado | **automaticamente a cada push na `main`** | **ao criar uma tag de versão** (`v1.2.3`) |
| Banco (Cloud SQL) | `db-f1-micro`, **sem backups** | `db-g1-small`, backups diários (14 dias), proteção contra exclusão |
| Horário ligado | **nunca liga sozinho**: só quando alguém acorda para testar (2h, depois hiberna) | o do produto, todo dia (ajustável) |
| API | até 1 instância | até 4 instâncias (ver "Escalar") |
| Dados | de exemplo (barraca ou box); **nunca copie dados da produção** | reais |
| Telas | faixa amarela **"AMBIENTE DE TESTES"** em todas as páginas | sem faixa |
| Quem pode publicar (GitHub) | só workflow rodando na `main` | só workflow rodando numa tag `v*` |

Por que um projeto por ambiente e por produto: um erro testando na homologação (apagar o banco, trocar uma permissão)
não tem como atingir a produção, e um problema num produto não derruba o outro.

### Custo aproximado

Estimativa da ordem de grandeza, em US$ por mês, na região de São Paulo. Confira na
[calculadora do GCP](https://cloud.google.com/products/calculator) com as suas escolhas: os preços mudam.

| Peça (por produto) | Homologação (hibernada, ~10 h de teste/mês) | Produção |
|---|---|---|
| Cloud SQL `db-g1-small` | disco de 10 GB (~2–3) + horas ligadas (centavos) | ~0,05/h ligada + disco + backups |
| Cloud Run (API + Keycloak com instância mínima) | ~0 (escala a zero; cobrado só enquanto testa) | ~0,056/h ligada + uso real |
| Firebase Hosting, Scheduler, Secret Manager, Artifact Registry | ~0–1 (faixa gratuita) | ~1–3 |
| **Total** | **≈ US$ 3–5** | Swell 7h–20h **≈ 45–55**; Roots 5h–23h **≈ 60–70**; 24/7 **≈ 85–95** cada |

Para economizar mais na produção: tirar a instância mínima da API (`SERVICOS_SEMPRE_PRONTOS="<produto>-keycloak"`)
troca alguns dólares por uma espera de alguns segundos no 1º acesso depois de um tempo parado.

### Fluxo do dia a dia (igual nos dois produtos)

```
 PR aberto ──► testes (CI)
 merge na main ──► testes ──► deploy na HOMOLOGAÇÃO (API e telas, cada repositório o seu)
                                   │  acorde a homologação e teste no celular
                                   ▼
 tag v1.2.3 ──► testes ──► deploy na PRODUÇÃO
```

1. Faça merge na `main` nos dois repositórios do produto (API e frontend). O GitHub publica na homologação.
2. Acorde a homologação do produto para testar (ela fica dormindo para não custar):
   ```powershell
   .\gcp\despertador.ps1 swell homologacao acordar      # liga por 2h e volta a dormir sozinha
   ```
   Abra `https://<projeto-de-homologacao>.web.app` (a faixa amarela confirma que é o ambiente de testes).
3. Tudo certo? Crie a **mesma tag** nos dois repositórios do produto, a partir do commit testado:
   ```powershell
   git tag v1.2.3
   git push origin v1.2.3
   ```
   Ou pelo GitHub: *Releases → Draft a new release → Choose a tag → v1.2.3*.
4. Para voltar uma versão na produção: crie uma tag nova a partir do commit anterior (`git tag v1.2.4 <commit>`),
   ou volte o tráfego no Console: *Cloud Run → `<produto>-api` → Revisões → Gerenciar tráfego*.

Ordem quando a versão muda a API e as telas juntas: publique a **API primeiro** (as telas novas podem depender
dela; a API nova continua aceitando as telas antigas).

## Arquitetura (igual em cada projeto)

```
 Clientes / equipe
          │  HTTPS
          ▼
 Firebase Hosting ───────── telas Angular (repositório de frontend; sempre no ar)
          │  /api/**
          ▼
 Cloud Run: <produto>-api ─────┐        Cloud Run: <produto>-keycloak ◄── login das telas (PKCE)
   escala a zero sozinha       │          1 instância, cache local, só o realm do produto
                               ▼  IP privado (Direct VPC egress)
                     Cloud SQL PostgreSQL 16 <produto>-db (sem IP público)
                       bancos: <app> (RLS) + keycloak
                               ▲
 Cloud Scheduler (15 em 15 min) ─► Cloud Run Job: <produto>-despertador ─► liga/desliga banco e instâncias mínimas
```

Região: `southamerica-east1` (São Paulo). Segredos: Secret Manager. Imagens: Artifact Registry (repositório
`<produto>`). Cada projeto tem tudo isso só para ele.

## Primeira instalação

Para cada produto, faça **primeiro a homologação** e, quando estiver funcionando, repita para a produção.

1. No Console do GCP, crie os projetos (ex.: `roots-homologacao` e `roots-producao`), ligados à sua conta de
   faturamento.
2. Ajuste os arquivos do produto: pelo menos `PROJETO`, `ADMIN_EMAIL` e `REPOS_GITHUB` (a API e o frontend do produto)
   em `gcp/ambientes/<produto>-homologacao.env` e `<produto>-producao.env`. Faça commit.
3. Abra o **Cloud Shell** (tem gcloud, docker, node e envsubst) e clone **os repositórios lado a lado** (o deploy
   pega o código da API na pasta irmã: `../solutions-praia-api` no Swell, `../solutions-roots-api` na Roots):
   ```bash
   git clone https://github.com/SEU-USUARIO/solutions-infra.git
   git clone https://github.com/SEU-USUARIO/solutions-roots-api.git
   cd solutions-infra
   ```
   Crie a infraestrutura (seguro rodar de novo; repositórios também podem ir como argumentos depois do ambiente):
   ```bash
   bash gcp/setup.sh roots homologacao
   ```
4. Primeiro deploy do backend (API, Keycloak, despertador). Com a API em outra pasta, use `API_DIR=<pasta>`:
   ```bash
   bash gcp/deploy.sh roots homologacao
   ```
   No Cloud Shell, as imagens são montadas pelo **Cloud Build**, dentro da rede do Google: só o código sobe. O Cloud
   Shell limita conexões, e enviar imagens grandes com `docker push` falha com "connection refused" no Artifact
   Registry. No GitHub Actions o deploy usa `docker` normalmente. Para forçar um dos dois: `CONSTRUIR_COM=docker` ou
   `CONSTRUIR_COM=cloudbuild`. Se o deploy for repetido depois de uma falha, as imagens que já estão no registro são
   reaproveitadas.
5. Publique as telas pelo repositório de frontend do produto (push na `main`, ou
   `npx ng build && npx firebase-tools@13 deploy --only hosting --project <PROJETO>`).
6. Primeiro acesso, com a senha inicial (o Keycloak obriga a trocar no 1º login):
   ```bash
   gcloud secrets versions access latest --secret admin-senha-inicial --project <PROJETO>
   ```
   - **Swell**: `https://<PROJETO>.web.app/admin`, usuário **admin**. Depois cadastre as barracas (já com o gerente).
   - **Roots**: `https://<PROJETO>.web.app/plataforma`, usuário **master**. Depois cadastre as academias (já com o
     primeiro gestor).
7. Repita os passos 3 a 6 com `producao`. Rodando à mão na produção, o script pede para digitar o ID do projeto,
   para ninguém publicar lá por engano.

### Homologação do Swell criada antes da separação

A homologação do Swell (`swell-homologacao`) foi criada quando os recursos se chamavam `praia-*`. Como ela só tem
dados de teste, o caminho é criar os recursos novos (`swell-*`) e apagar os antigos:

1. `bash gcp/setup.sh swell homologacao` e `bash gcp/deploy.sh swell homologacao` (cria banco, Keycloak, API e
   despertador novos, com senhas novas; a barraca de exemplo volta na 1ª subida).
2. Publique as telas de novo (o `firebase.json` do frontend agora repassa `/api` para `swell-api`).
3. Confira que tudo funciona e apague os antigos, nesta ordem (o banco tem que ser o último):
   ```bash
   P=swell-homologacao; R=southamerica-east1
   gcloud scheduler jobs delete praia-despertador --location $R --project $P
   gcloud run jobs delete praia-despertador --region $R --project $P
   gcloud run services delete praia-api --region $R --project $P
   gcloud run services delete praia-keycloak --region $R --project $P
   gcloud sql instances delete praia-db --project $P
   gcloud artifacts repositories delete praia --location $R --project $P
   for sa in praia-api praia-keycloak praia-despertador praia-deployer; do
     gcloud iam service-accounts delete $sa@$P.iam.gserviceaccount.com --project $P
   done
   gcloud secrets delete praia-admin-senha-inicial --project $P
   ```
   A rede `praia-vpc` só pode ser apagada depois do banco (o peering com o Cloud SQL leva alguns minutos para sair):
   `gcloud compute addresses delete praia-sql-range --global --project $P`,
   `gcloud compute networks subnets delete praia-subnet --region $R --project $P` e
   `gcloud compute networks delete praia-vpc --project $P`.
4. No GitHub, troque a variável `GCP_DEPLOYER_SA_HOMOLOGACAO` dos dois repositórios do Swell pela conta nova
   (`swell-deployer@...`, o setup imprime). Se a variável `GCP_INSTANCIA_SQL` existir, apague-a (o padrão agora é
   `swell-db`).

### Deploy contínuo (GitHub Actions)

Os repositórios são privados no plano gratuito do GitHub, onde os *Environments* não estão disponíveis. Por isso cada
ambiente usa **variáveis do repositório com o nome do ambiente no final**. Nos **dois repositórios de cada produto**
(API e frontend, com os valores do projeto daquele produto): *Settings → Secrets and variables → Actions → Variables →
New repository variable*. O `setup.sh` imprime os valores no final:

| Variável | O que é |
|---|---|
| `GCP_PROJETO_HOMOLOGACAO` / `GCP_PROJETO_PRODUCAO` | ID do projeto GCP do produto no ambiente |
| `GCP_WIF_PROVIDER_HOMOLOGACAO` / `GCP_WIF_PROVIDER_PRODUCAO` | provedor do Workload Identity Federation do projeto |
| `GCP_DEPLOYER_SA_HOMOLOGACAO` / `GCP_DEPLOYER_SA_PRODUCAO` | conta de serviço `<produto>-deployer` do projeto |
| `DEPLOY_GCP` = `true` | liga os deploys (sem ela, os pushes rodam só os testes e os deploys aparecem como "skipped") |

Se faltar alguma variável, o deploy para logo no primeiro passo dizendo qual é.

O workflow da **API** baixa este repositório (`solutions-infra`) para rodar `gcp/deploy.sh <produto> <ambiente>`.
Como ele é **privado**, crie no repositório da API o segredo `INFRA_REPO_TOKEN` (*Settings → Secrets and variables →
Actions → Secrets*) com um token de leitura deste repositório (GitHub → *Settings → Developer settings → Fine-grained
tokens*, acesso só a `solutions-infra`, permissão *Contents: Read*, validade de 1 ano; o mesmo token serve para as
duas APIs). Os frontends não precisam: eles só publicam no Firebase.

Mudanças aqui (horário, tamanho do banco, limites) valem no **próximo deploy** do produto naquele ambiente: um push na
`main` da API (homologação) ou uma tag nova (produção). Para aplicar sem esperar, rode
`bash gcp/deploy.sh <produto> <ambiente>`.

Regras dos workflows:

- **Segurança:** não há chave de conta de serviço guardada no GitHub. O login usa Workload Identity Federation, e o
  próprio GCP só aceita deploy vindo da `main` (homologação) ou de uma tag `v*` (produção), dos repositórios daquele
  produto. Só os jobs de deploy podem pedir esse login; os testes e os pull requests não.
- **Tempo:** cada job tem limite (testes 15–20 min, deploy 45 min), para um travamento não consumir os 2.000
  minutos/mês do plano gratuito.
- **Deploy rápido:** as imagens do Keycloak e do despertador levam o hash da própria pasta como tag; um push só na API
  reaproveita as duas do registro (não constrói nem reinicia o Keycloak). A imagem da API usa cache de camadas
  guardado no próprio Artifact Registry (`<produto>-api:cache`): com o `pom.xml` igual, só o código é recompilado.
- **Trava do ambiente dormindo:** nos pushes que publicam (`main` e tags `v*`), o primeiro job (`ambiente`, ~20 s) lê
  pela API do Cloud SQL se o banco do ambiente de destino está ligado (`ALWAYS` + `RUNNABLE`). Se estiver hibernado,
  **testes e deploy são pulados** e a execução termina com o aviso "Ambiente dormindo" e as instruções no resumo.
  Para publicar: acorde (`.\gcp\despertador.ps1 <produto> homologacao acordar`), espere terminar e clique em
  **Re-run all jobs**. Pull requests não passam pela trava (só testes). O nome da instância é `<produto>-db`; se for
  outro, crie a variável do repositório `GCP_INSTANCIA_SQL`. Por segurança, o `deploy.sh` rodando no CI também para
  na hora (em vez de acordar) se encontrar o ambiente hibernado; rodando à mão, continua acordando por 1h.
- **Ordem numa versão nova:** crie a tag primeiro na API, espere o deploy dela terminar e só então no frontend.
- **Este repositório** (`solutions-infra`) tem o workflow *Verificar*: shellcheck e `gcp/testes/verificar.sh`
  (sintaxe, produtos/ambientes, realms, arquivos do Cloud Run e o despertador com um gcloud simulado), sem acessar o
  GCP. Rode o mesmo antes do push: `bash gcp/testes/verificar.sh`.
- **Sem proteção de branch:** no plano gratuito, em repositório privado, o GitHub não impede push na `main` com teste
  quebrado. O deploy não roda se os testes falharem, mas o código entra na `main`. Prefira trabalhar em branch e
  abrir pull request, olhando os testes antes do merge.

### Domínio próprio

Preencha `DOMINIO` no arquivo do produto/ambiente (ex.: `app.swell.flexsolutionsit.com.br` no Swell,
`app.roots.flexsolutionsit.com.br` na Roots, `teste.swell.flexsolutionsit.com.br` numa homologação; o endereço sem `app.` fica para a landing page), conecte o domínio
no Console do Firebase daquele projeto (Hosting → Adicionar domínio personalizado) e faça deploy. No Swell, a URL do
QR Code passa a usar o domínio: decida o endereço da produção **antes de imprimir os QR Codes**.

Atenção: o endereço permitido no login (`redirectUris` do cliente `praia-web` ou `roots-web`) é gravado **só na
primeira** subida do Keycloak. Se trocar de domínio depois, ajuste no console do Keycloak: realm do produto → Clients
→ `praia-web` / `roots-web` → Valid redirect URIs.

## Hibernação (economia fora do horário)

| Peça | Ligado | Hibernado |
|---|---|---|
| Cloud SQL | ligado (`ALWAYS`) | **parado** (`NEVER`): paga só o disco |
| Keycloak | 1 instância mínima | **0 instâncias** |
| API | 1 instância mínima (sem espera no 1º acesso) | **0 instâncias** (escala a zero) |
| Telas (Firebase) | no ar | no ar (o Swell mostra "Estamos fechados agora") |

O despertador de cada projeto roda a cada 15 min e decide pelo relógio de São Paulo, **só para o seu produto**:
ligar ou desligar o Swell nunca mexe na Roots, e vice-versa. Na produção, liga no horário configurado; na
homologação (`DIAS="0"`), **só liga quando alguém acorda**. Tudo é idempotente.

### Acordar fora do horário (ou para testar)

Do seu computador (Windows), com o `gcloud` logado:

```powershell
.\gcp\despertador.ps1 swell homologacao acordar      # liga a homologação do Swell por 2h
.\gcp\despertador.ps1 roots homologacao acordar 4    # a da Roots por 4h
.\gcp\despertador.ps1 swell homologacao hibernar     # desliga agora
.\gcp\despertador.ps1 roots producao acordar 6       # produção fora do horário, por 6h (pede confirmação)
.\gcp\despertador.ps1 swell producao status
```

No Cloud Shell / Linux: `bash gcp/despertador-cli.sh roots homologacao acordar 2`.

Pelo navegador (inclusive celular): Console do GCP (escolha o projeto) → **Cloud Run → Jobs → `<produto>-despertador`
→ Executar com substituições** → argumentos `acordar` e `3`.

- Ligar leva de **1 a 3 minutos** (o banco é o mais lento).
- Passado o prazo, o próprio agendamento hiberna de novo. Não precisa lembrar de desligar.
- Produção desligada num dia inteiro (chuva, feriado):
  `gcloud scheduler jobs pause <produto>-despertador --location southamerica-east1 --project <PROJETO>` e depois `... resume`.

### Mudar o horário ou os dias

Edite o arquivo do produto/ambiente (`HORA_ACORDAR`, `HORA_HIBERNAR`, `DIAS`, `SERVICOS_SEMPRE_PRONTOS`) e faça
deploy. Ligado o dia todo: `HORA_ACORDAR=0` e `HORA_HIBERNAR=24`. Para mudar na hora, sem deploy:

```powershell
gcloud run jobs update roots-despertador --region southamerica-east1 --project <PROJETO> --update-env-vars HORA_HIBERNAR=22
```

O horário mostrado aos clientes do Swell na tela de "fechado" fica no frontend, em `src/app/core/config.ts`.

### Para não esquecer

- Backups automáticos da produção rodam às **7h30** (Brasília), quando o banco já está ligado nos dois produtos.
- Com o banco hibernado, **ninguém usa o sistema** daquele produto, nem a equipe: acorde antes.
- Um deploy à mão com o ambiente hibernado acorda o ambiente por 1h automaticamente.

## Escalar

A API escala sozinha até `MAX_API` instâncias (cada uma com 80 requisições simultâneas). Para mais capacidade na
produção: aumente `MAX_API` e, junto, o `SQL_TIER` (o banco precisa aguentar as conexões: cada instância da API usa
até 5, o Keycloak até 10; `db-f1-micro` aceita ~25, `db-g1-small` ~50). Trocar o tier aplica com alguns minutos fora
do ar; faça fora do horário.

## Avisos no celular da equipe do Swell (push)

- **App web instalada (PWA)**: Web Push padrão com chaves VAPID, que o `setup.sh` do Swell gera no Secret Manager de
  cada projeto. Nada a configurar no Firebase. Cada ambiente tem as próprias chaves: o celular ativa os avisos
  separadamente na homologação e na produção.
- **App Android nativo** (futuro): usa o Firebase Cloud Messaging do **mesmo projeto**. O `setup.sh` do Swell já ativa
  a API do FCM e dá à conta `swell-api` o papel *Firebase Cloud Messaging API Admin*. No Console do Firebase →
  Configurações do projeto → **Adicionar app Android** com o pacote `br.com.solutions.praia.equipe` (um app para cada
  ambiente, ou um *build flavor* por ambiente).

## Segurança em produção

- Banco **sem IP público**, só acessível pela rede privada; conexões com TLS obrigatório.
- A aplicação conecta com `<app>_app` (criado pelo Flyway, sem `SUPERUSER`/`BYPASSRLS`): o Row-Level Security vale
  para ela.
- Cada serviço tem conta de serviço própria e lê só os próprios segredos; cada produto fica num projeto separado.
- Keycloak: só o realm do produto, sem usuários de teste, admin inicial (`admin` no Swell, `master` na Roots) com
  troca obrigatória de senha, bloqueio após 5 senhas erradas.
- Swagger desligado em produção; só o health check do Actuator fica exposto (sem detalhes).
- Nenhum projeto compartilha nada com outro: senhas, chaves VAPID e usuários são diferentes em cada um.

Depois do primeiro deploy de cada projeto:

- Entre no console do Keycloak (`https://<produto>-keycloak-....run.app`, usuário `bootstrap-admin`, senha no segredo
  `keycloak-bootstrap-password`), crie um administrador permanente no realm `master` e desative o `bootstrap-admin`.

## Pontos a confirmar no seu projeto

- **Firebase Hosting → Cloud Run em `southamerica-east1`**: confira se a região aparece na lista de regiões aceitas
  pelos rewrites do Firebase. Se não aparecer, a alternativa é colocar a API em uma região aceita ou usar um Load
  Balancer na frente.
- **Políticas da organização**: se o projeto estiver numa organização com *Domain restricted sharing*, o acesso
  público (`allUsers`) aos serviços é bloqueado e precisa de exceção.
