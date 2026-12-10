# Keycloak ÚNICO da VM de testes, com os dois realms: roots (Roots) e praia (Swell).
# Contexto = keycloak/ (vm/compose.yml). Mesma base do keycloak/Dockerfile (Cloud Run, um realm por imagem).
# Os dois arquivos de realm usam as mesmas variáveis (${REALM_URL_PUBLICA}...); aqui cada um ganha o prefixo do
# produto (${ROOTS_REALM_...} e ${SWELL_REALM_...}) para os dois valores conviverem no mesmo contêiner.

FROM alpine:3.20 AS realms
COPY realm-roots.json realm-praia.json /realms/
RUN sed -i 's/\${REALM_/${ROOTS_REALM_/g' /realms/realm-roots.json \
 && sed -i 's/\${REALM_/${SWELL_REALM_/g' /realms/realm-praia.json

FROM quay.io/keycloak/keycloak:26.0.7 AS builder
ENV KC_DB=postgres \
    KC_HEALTH_ENABLED=true \
    # métricas em :9000/metrics (interface de gerenciamento, só na rede interna): job "keycloak" do Prometheus
    KC_METRICS_ENABLED=true \
    KC_CACHE=local
RUN /opt/keycloak/bin/kc.sh build

FROM quay.io/keycloak/keycloak:26.0.7
COPY --from=builder /opt/keycloak/ /opt/keycloak/
# importados só na primeira subida (realm que já existe é ignorado)
COPY --from=realms /realms/ /opt/keycloak/data/import/
ENV KC_HTTP_ENABLED=true \
    KC_HTTP_PORT=8080 \
    # HTTPS termina no Caddy; o Keycloak confia nos headers X-Forwarded-*
    KC_PROXY_HEADERS=xforwarded
ENTRYPOINT ["/opt/keycloak/bin/kc.sh"]
CMD ["start", "--optimized", "--import-realm"]
