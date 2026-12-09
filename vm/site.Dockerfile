# Site estático sem build (site institucional da Flex, repositório site-flexSolutions): só copia os arquivos para um
# Caddy. Contexto = pasta do repositório do site; o que não vai para a imagem está em site.Dockerfile.dockerignore.
# Endereço: a raiz do domínio de cada ambiente (homologação: hml.DOMINIO; produção: DOMINIO), pelo vm/Caddyfile.
FROM caddy:2.8-alpine
COPY . /srv
# Endereços limpos (/pagina abre pagina.html, como o cleanUrls do Firebase); página inexistente volta para a inicial.
# HTML sem cache (publicação aparece na hora); CSS, JS, imagens e fontes por 1 dia.
RUN printf '%s\n' \
  ':80 {' \
  '  root * /srv' \
  '  encode gzip' \
  '  @estatico path *.css *.js *.svg *.png *.jpg *.jpeg *.webp *.ico *.woff *.woff2' \
  '  header @estatico Cache-Control "public, max-age=86400"' \
  '  header -Server' \
  '  header X-Content-Type-Options nosniff' \
  '  header Referrer-Policy strict-origin-when-cross-origin' \
  '  @html not path *.css *.js *.svg *.png *.jpg *.jpeg *.webp *.ico *.woff *.woff2' \
  '  header @html Cache-Control "no-cache"' \
  '  try_files {path} {path}.html {path}/index.html /index.html' \
  '  file_server' \
  '}' > /etc/caddy/Caddyfile
