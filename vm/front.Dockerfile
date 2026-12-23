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
 && if [ -f seo/gerar.mjs ]; then node seo/gerar.mjs /site; fi \
 && cp -r dist/*/browser/. /site/app/

FROM caddy:2.8-alpine
COPY --from=build /site /srv
# /app/...: SPA (rota desconhecida volta para o index.html do app). index/manifest/service worker sem cache; arquivos
# com hash, cache longo. Resto: landing (página inexistente volta para a página inicial dela); pastas da landing, como
# /surf/ (projeto de surf do Swell, landing/surf/) e /itacare/ (portal turístico do Swell Go, landing/itacare/), usam
# o index.html delas. Sem a barra final, redireciona: senão os
# arquivos relativos da página (style.css...) viriam da raiz. /app/surf/ (endereço antigo) → /surf/, só onde ele existe.
# Buscadores (SEO): seo/gerar.mjs do repositório, se existir, gera as páginas por idioma, o sitemap.xml e o robots.txt.
# Homologação (hml.* e *.sslip.io) e as telas com código de reserva ou login saem com X-Robots-Tag: noindex. Landing com
# 404.html: endereço inexistente responde 404 com ela; sem 404.html, volta para a página inicial, como antes.
# Swell Go: a raiz é a página inicial (landing/index.html: apresentação, destino pela localização e minhas reservas),
# a página de vendas fica em landing/landing/ (/landing/) e o portal em landing/itacare/; /itacareDestino/ ou
# /itacaredestino/ (endereços antigos, qualquer maiúscula/minúscula) → /itacare/.
RUN printf '%s\n' \
  ':80 {' \
  '  root * /srv' \
  '  encode gzip' \
  '  redir /app /app/ 308' \
  '  @itacareantigo {' \
  '    path_regexp ^/(?i:itacaredestino)(/.*)?$' \
  '    file /itacare/index.html' \
  '  }' \
  '  redir @itacareantigo /itacare/ 308' \
  '  @pasta {' \
  '    path_regexp ^(/[A-Za-z0-9-]+)+$' \
  '    file {path}/index.html' \
  '  }' \
  '  redir @pasta {path}/ 308' \
  '  @surfantigo {' \
  '    path /app/surf /app/surf/*' \
  '    file /surf/index.html' \
  '  }' \
  '  redir @surfantigo /surf/ 308' \
  '  @semcache path / *.html /*/en/ /*/es/ /landing/*/ /index.html /script.js /style.css /*/ /*/index.html /*/script.js /*/style.css /app/ /app/index.html /app/manifest.webmanifest /app/ngsw-worker.js /app/ngsw.json /app/safety-worker.js /app/worker-basic.min.js' \
  '  header @semcache Cache-Control "no-cache"' \
  '  @hash path_regexp \-[A-Z0-9]{8,}\.(js|css)$' \
  '  header @hash Cache-Control "public, max-age=31536000, immutable"' \
  '  @naoindexar header_regexp Host (^|\.)hml\.|\.sslip\.io' \
  '  header @naoindexar X-Robots-Tag "noindex, nofollow"' \
  '  @privadas path /app/reserva/* /app/saque/* /app/painel /app/painel/* /app/plataforma /app/plataforma/* /app/entrar /app/entrar/*' \
  '  header @privadas X-Robots-Tag "noindex"' \
  '  @inexistente {' \
  '    not path /app/*' \
  '    not file {path} {path}.html {path}/index.html' \
  '    file /404.html' \
  '  }' \
  '  handle @inexistente {' \
  '    error 404' \
  '  }' \
  '  handle_errors {' \
  '    @com404 file /404.html' \
  '    rewrite @com404 /404.html' \
  '    file_server' \
  '  }' \
  '  handle /app/* {' \
  '    try_files {path} {path}/index.html /app/index.html' \
  '    file_server' \
  '  }' \
  '  handle {' \
  '    try_files {path} {path}.html {path}/index.html /index.html' \
  '    file_server' \
  '  }' \
  '}' > /etc/caddy/Caddyfile
