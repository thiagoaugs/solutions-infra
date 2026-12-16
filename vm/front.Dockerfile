# Landing + telas Angular de um produto (Roots, Swell ou Swell Go): landing na raiz do domínio, app em /app/.
# Contexto = pasta do repositório do frontend: a landing é a pasta landing/ (HTML estático, sem build).
# Repositório sem landing/: a raiz só leva para o app (/app/).
# O /api é encaminhado pelo Caddy principal (vm/Caddyfile) direto para a API, antes de chegar aqui.

FROM node:24-alpine AS build
WORKDIR /src
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY . .
# --base-href /app/: o app gera os links, o service worker e o manifest a partir de /app/
RUN npx ng build --base-href /app/ \
 && mkdir -p /site/app \
 && if [ -d landing ]; then cp -r landing/. /site/; \
    else printf '<!doctype html><meta http-equiv="refresh" content="0; url=/app/"><a href="/app/">Abrir o app</a>\n' > /site/index.html; fi \
 && rm -f /site/README.md \
 && cp -r dist/*/browser/. /site/app/

FROM caddy:2.8-alpine
COPY --from=build /site /srv
# /app/...: SPA (rota desconhecida volta para o index.html do app). index/manifest/service worker sem cache; arquivos
# com hash, cache longo. Resto: landing (página inexistente volta para a página inicial dela); pastas da landing, como
# /surf/ (projeto de surf do Swell, landing/surf/) e /itacareDestino/ (portal turístico do Swell Go, landing/itacareDestino/), usam
# o index.html delas. Sem a barra final, redireciona: senão os
# arquivos relativos da página (style.css...) viriam da raiz. /app/surf/ (endereço antigo) → /surf/, só onde ele existe.
# Swell Go: a página de vendas fica em landing/landing/ (/landing/) e o portal em landing/itacareDestino/; onde existe
# /landing/, a raiz vai para lá, e /itacare/ ou /itacaredestino/ (endereços antigos ou digitados) → /itacareDestino/.
RUN printf '%s\n' \
  ':80 {' \
  '  root * /srv' \
  '  encode gzip' \
  '  redir /app /app/ 308' \
  '  @raizlanding {' \
  '    path /' \
  '    file /landing/index.html' \
  '  }' \
  '  redir @raizlanding /landing/ 302' \
  '  @itacareantigo {' \
  '    path_regexp ^/(itacare|itacaredestino|ItacareDestino)(/.*)?$' \
  '    file /itacareDestino/index.html' \
  '  }' \
  '  redir @itacareantigo /itacareDestino/ 308' \
  '  @pasta {' \
  '    path_regexp ^/[A-Za-z0-9-]+$' \
  '    file {path}/index.html' \
  '  }' \
  '  redir @pasta {path}/ 308' \
  '  @surfantigo {' \
  '    path /app/surf /app/surf/*' \
  '    file /surf/index.html' \
  '  }' \
  '  redir @surfantigo /surf/ 308' \
  '  @semcache path / /index.html /script.js /style.css /*/ /*/index.html /*/script.js /*/style.css /app/ /app/index.html /app/manifest.webmanifest /app/ngsw-worker.js /app/ngsw.json /app/safety-worker.js /app/worker-basic.min.js' \
  '  header @semcache Cache-Control "no-cache"' \
  '  @hash path_regexp \-[A-Z0-9]{8,}\.(js|css)$' \
  '  header @hash Cache-Control "public, max-age=31536000, immutable"' \
  '  handle /app/* {' \
  '    try_files {path} {path}/index.html /app/index.html' \
  '    file_server' \
  '  }' \
  '  handle {' \
  '    try_files {path} {path}.html {path}/index.html /index.html' \
  '    file_server' \
  '  }' \
  '}' > /etc/caddy/Caddyfile
