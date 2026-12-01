# Keycloak de produção (Cloud Run), um por produto, cada um com só o realm do seu produto.
# Build "otimizado": as opções de build ficam gravadas na imagem, então a subida é mais rápida
# (importante porque o serviço hiberna à noite e liga de manhã).
# O deploy.sh monta o contexto do build com este Dockerfile e keycloak/realm-<app>.json copiado como realm.json.
# À mão:  mkdir /tmp/kc && cp keycloak/Dockerfile /tmp/kc/ && cp keycloak/realm-roots.json /tmp/kc/realm.json
#         docker build -t roots-keycloak /tmp/kc

FROM quay.io/keycloak/keycloak:26.0.7 AS builder
ENV KC_DB=postgres \
    KC_HEALTH_ENABLED=true \
    # 1 instância só (max-instances=1 no Cloud Run): cache local, sem cluster
    KC_CACHE=local
RUN /opt/keycloak/bin/kc.sh build

FROM quay.io/keycloak/keycloak:26.0.7
COPY --from=builder /opt/keycloak/ /opt/keycloak/
# Realm de produção do produto: importado só na primeira subida (se o realm já existir, é ignorado).
# Os ${REALM_*} dentro dele vêm das variáveis do serviço (gcp/servicos/keycloak.yaml).
COPY realm.json /opt/keycloak/data/import/realm.json
ENV KC_HTTP_ENABLED=true \
    KC_HTTP_PORT=8080 \
    # HTTPS termina no Google; o Keycloak confia nos headers X-Forwarded-*
    KC_PROXY_HEADERS=xforwarded
ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
CMD ["start", "--optimized", "--import-realm"]
