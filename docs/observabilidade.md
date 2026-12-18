# Observabilidade: métricas, logs, alertas e painéis

Cada VM monitora a si mesma com **Prometheus**, **Alertmanager** e **Grafana**, no mesmo docker compose das apps
(`vm/compose.monitoramento.yml`). Os alertas chegam no **Telegram**. Só a **produção** manda os logs para o Grafana
(**Loki**, `vm/compose.logs.yml`); na homologação eles ficam no painel (Dozzle) e no `vm.sh homologacao logs`.
Na homologação o monitoramento só liga com 4 GB ou mais (`e2-medium`): na `e2-small` não coube (ver
[Custo de recursos](#custo-de-recursos)).

```
                    ┌──────────── VM ─────────────────────────────────────────────────────┐
 você ── HTTPS ──▶  │ Caddy ──▶ Grafana ──▶ Prometheus ──▶ Alertmanager ──▶ Telegram        │
                    │                        │  coleta a cada 30 s                           │
                    │   node-exporter (VM) ◀─┤  cadvisor (contêineres)  blackbox (HTTPS)     │
                    │   roots-api / swell-api /actuator/prometheus   keycloak :9000/metrics  │
                    │   postgres-exporter (contêiner na homologação, Cloud SQL na produção)  │
                    │   logs (só produção): contêineres ──▶ Alloy ──▶ Loki (7 dias) ◀── Grafana │
                    └──────────────────────────────────────────── heartbeat ──▶ healthchecks.io
```

| O quê | Onde |
|---|---|
| Painéis | `https://monitor.DOMINIO` (homologação: `monitor.hml.DOMINIO`), usuário `admin`, senha `GRAFANA_SENHA` do `vm/.env` |
| Alertas ativos e silêncios | no Grafana: menu **Alertas › Alertmanager** (ou o painel "Situação agora") |
| Regras de alerta | `vm/monitoramento/prometheus/regras/*.yml` (VM, contêineres, apps, o próprio monitoramento) |
| Logs | produção: no Grafana, **Explorar › Loki** (ex.: `{servico="roots-api"} |= "pedido"`) ou a seção "Logs" do painel; homologação: painel (Dozzle) em `painel.hml.DOMINIO` ou `bash vm/vm.sh homologacao logs <serviço>` |
| Painel "Visão geral" | `vm/monitoramento/grafana/paineis/visao-geral.json` |
| Configuração gerada na VM | `vm/monitoramento-gerado/` (fora do git; o `vm/monitoramento.sh` escreve a cada `atualizar`) |

Só o Grafana é público (pelo Caddy, com login). Prometheus, Alertmanager, exportadores e o `/actuator` das APIs só
existem na rede interna do compose (o Caddy só repassa `/api/*` para as APIs).

## Primeira vez (em cada ambiente)

1. **DNS**: crie o registro `monitor` (homologação: `monitor.hml`), tipo A, para o IP da VM
   (`bash vm/vm.sh <ambiente> dns` lista todos). O HTTPS sai sozinho quando o DNS responder.
2. **Bot do Telegram**:
   - no Telegram, fale com **@BotFather** → `/newbot` → guarde o token (`123456789:AA...`);
   - crie um grupo (ex.: "Solutions alertas"), adicione o bot e mande qualquer mensagem no grupo;
   - abra `https://api.telegram.org/bot<TOKEN>/getUpdates` no navegador e copie o `chat.id` (grupos são negativos,
     ex.: `-1001234567890`).
3. **Na VM** (`bash vm/vm.sh <ambiente> ssh`), acrescente ao `/opt/solutions/solutions-infra/vm/.env`:
   ```bash
   TELEGRAM_BOT_TOKEN=123456789:AA...
   TELEGRAM_CHAT_ID=-1001234567890
   ```
   Um grupo para os dois ambientes basta: cada mensagem diz `homologacao` ou `producao`.
4. **Heartbeat (recomendado, principalmente na produção)**: o Alertmanager mora na própria VM, então não consegue
   avisar que a VM inteira caiu. Para isso, crie um check gratuito no [healthchecks.io](https://healthchecks.io)
   (período 1 min, tolerância 5 min), ligue a integração dele com o Telegram e ponha a URL de ping no `.env`:
   ```bash
   ALERTA_HEARTBEAT_URL=https://hc-ping.com/<uuid>
   ```
   O alerta `Heartbeat` fica sempre disparado e o Alertmanager pinga essa URL a cada minuto; se parar (VM desligada,
   Docker parado, disco cheio...), o healthchecks.io avisa.
5. `sudo bash vm/atualizar.sh` (ou qualquer publicação). Ele mostra "alertas: Telegram (chat ...)" quando o canal
   está certo. Sem token, os alertas aparecem só no Grafana.

A senha do Grafana é gerada uma vez (`sudo grep GRAFANA_SENHA vm/.env`) e vale só na primeira subida; depois, troque
pela tela de perfil do Grafana.

## O que é alertado

🔴 **crítico** (repete a cada 1 h enquanto não resolver) · 🟠 **aviso** (repete a cada 12 h) · ✅ resolvido

| Área | Alerta | Quando |
|---|---|---|
| VM | `VMMemoriaAcabando` 🔴 / `VMMemoriaAlta` 🟠 | memória livre < 10% por 5 min / < 20% por 15 min |
| | `VMProcessoMortoPorFaltaDeMemoria` 🔴 | o kernel matou um processo (OOM) |
| | `VMDiscoAcabando` 🔴 / `VMDiscoAlto` 🟠 / `VMDiscoEnchendoRapido` 🟠 | disco < 8% / < 20% / enche em < 24 h no ritmo atual |
| | `VMCpuAlta` 🟠, `VMTrocaAlta` 🟠, `VMReiniciou` 🟠 | CPU > 85% por 15 min, troca > 60% por 30 min, VM ligou há < 10 min |
| Contêineres | `ConteinerReiniciando` 🔴 | 3 reinícios em 15 min (loop) |
| | `ConteinerMemoriaNoLimite` 🟠, `ConteinerCpuAlta` 🟠 | > 90% do `mem_limit` por 10 min, > 90% de um núcleo por 15 min |
| Apps | `AppForaDoAr` 🔴 | API, Keycloak ou banco sem responder por 3 min |
| | `AppSemNenhumaCopia` 🔴 | o Prometheus não encontra nenhuma cópia da `swellgo-api` por 3 min |
| | `EnderecoForaDoAr` 🔴 / `EnderecoLento` 🟠 | endereço público sem 2xx/HTTPS por 3 min / > 3 s por 10 min |
| | `CertificadoVencendo` 🟠 | certificado com < 14 dias (o Caddy renova com 30: a renovação falhou) |
| | `ApiComErros` 🔴 | > 5% de respostas 5xx por 5 min (com movimento mínimo) |
| | `ApiLenta` 🟠, `ApiMemoriaJavaAlta` 🟠 | p95 > 2 s por 10 min, heap > 90% por 15 min |
| | `ApiSemConexaoNoBanco` 🔴 | requisições esperando conexão do pool (Hikari) por 5 min |
| Banco | `BancoForaDoAr` 🔴, `BancoConexoesAltas` 🟠 | PostgreSQL sem responder / > 80% de `max_connections` |
| Monitoramento | `ColetorForaDoAr`, `AlertaSemEnvio`, `PrometheusRegraComErro` 🟠 | o próprio monitoramento com problema |

O alerta mais grave cala o mais leve sobre a mesma coisa (ex.: `EnderecoForaDoAr` cala `EnderecoLento`).
Silenciar durante uma manutenção: Grafana › Alertas › Silêncios (escolha a fonte Alertmanager).

## Logs (Loki), só na produção

O **Alloy** lê o log de cada contêiner do compose pela API do Docker (socket só leitura) e manda para o **Loki**,
que guarda **7 dias** (`vm/monitoramento/loki/loki.yml`, `retention_period`).

Os dois ficam em `vm/compose.logs.yml`, que o `atualizar.sh` só inclui na **produção** (`LOGS=sim` no `vm/.env`).
Na homologação (`LOGS=nao`) saíram em dez/2026: faltava memória e o Loki caía. Lá, o `atualizar.sh` remove os
contêineres `loki` e `alloy` se existirem, o `vm/monitoramento.sh` gera os alvos deles vazios (sem coleta, sem
alerta `ColetorForaDoAr`) e tira a fonte Loki do Grafana. A seção "Logs" do painel fica sem dados lá; os logs
estão no painel (Dozzle) e no `vm.sh homologacao logs`. Os volumes antigos ficam na VM; para liberar o disco:
`sudo docker volume rm solutions_loki-dados solutions_alloy-dados`.

Na produção: Rótulos de cada
linha: `servico` (nome no compose), `ambiente` e `stream` (stdout/stderr); o Loki ainda detecta o nível pelo
conteúdo (`detected_level`: error, warn, info...).

Exemplos no Explorar (fonte Loki):

```
{servico="swell-api"} |= "Exception"                                    linhas com Exception na API do Swell
{servico=~"roots-api|swell-api"} | detected_level="error"               só os erros das APIs
sum by (servico) (count_over_time({servico=~".+"} | detected_level="error" [5m]))   erros por serviço
```

**Produção e dados de clientes**: os logs da produção têm dados de clientes (nomes, e-mails, pedidos). Eles ficam
só no disco da VM, por 7 dias, e só quem tem a senha do Grafana vê. Ao passar a senha adiante, lembre disso; para
guardar menos tempo, diminua o `retention_period`. O Dozzle (painel de logs ao vivo) continua só na homologação.

## Mudar alguma coisa

- **Regra nova ou limite diferente**: edite `vm/monitoramento/prometheus/regras/*.yml`, publique (push na main /
  tag) e o `atualizar.sh` reinicia o monitoramento. Confira antes:
  `docker run --rm --entrypoint promtool -v "$PWD/vm/monitoramento/prometheus:/p" prom/prometheus:v3.4.0 check rules /p/regras/*.yml`
- **Painel**: mude na tela (Tornar editável), exporte o JSON (Export › Export as JSON) e grave em
  `vm/monitoramento/grafana/paineis/`. Mudança só na tela some na próxima atualização. Pode criar painéis novos
  no mesmo lugar.
- **Endereços testados de fora**: `vm/monitoramento.sh` (bloco "alvos do blackbox").

## Custo de recursos

Na VM da homologação, depois de 1 dia, a pilha inteira usava ~550 MB (Prometheus ~120, Grafana ~117, Loki ~99,
Alloy ~80, o resto < 25 cada). Sem Loki e Alloy, ~370 MB (tetos ~700 MB); com eles, na produção, ~550 MB (tetos
~1,1 GB). Com as apps (~750-910 MB) a pilha inteira não cabia na `e2-small` (2 GB) da homologação: em dez/2026
ela foi para a troca e travou (85 MB livres, ~930 MB na troca, a CPU 70-90% do tempo esperando o disco). Primeiro a
homologação ficou sem Loki e Alloy; ainda assim as JVMs continuaram na troca (~600 MB) e a roots-api congelava 1-2
min a cada GC (Hikari "Thread starvation or clock leap detected", seguido de "Broken pipe"). Por isso a homologação
ficou **sem monitoramento nenhum**. Com a chegada do Swell Go (mais uma API, ~1,2 GB só de apps) a homologação
passou para a `e2-medium` (4 GB, ~US$ 12/mês a mais) e o monitoramento voltou, sem Loki e Alloy: apps + monitoramento
+ sistema ~1,9 GB. O `vm/atualizar.sh` decide pela memória real da VM (`MONITORAMENTO=sim` na homologação só com
4 GB ou mais), então ele não volta sozinho numa `e2-small`. Disco: o Prometheus guarda 15 dias ou 2 GB, o que vier primeiro;
o Loki (produção), 7 dias (com o movimento atual, poucas centenas de MB).

As APIs mandam o tempo de resposta em 8 faixas fixas (50 ms a 10 s, `management.metrics.distribution.slo` no
`application.yml` de cada uma), o bastante para o p95 e barato para o Prometheus.

## Problemas conhecidos

- O cAdvisor precisa ser **v0.56+** com o Docker 29 (armazenamento de imagens do containerd, padrão nas instalações
  novas): versões antigas não enxergam os contêineres. As imagens agora vêm do `ghcr.io/google/cadvisor`.
- O tráfego de rede da VM não aparece no node-exporter (ele roda na rede do compose); o de cada contêiner vem do
  cAdvisor.
