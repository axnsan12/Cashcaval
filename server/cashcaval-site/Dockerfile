# The cashcaval.cvjd.me site: nginx with the home pages, the Enable Banking callback page and
# assetlinks.json. The deploy workflow adds the web app (content/app) and the release APK
# (content/download) before it builds the image. docs/google-cloud-setup.md §6 describes the
# deploy.
FROM nginxinc/nginx-unprivileged:alpine
LABEL org.opencontainers.image.source="https://github.com/axnsan12/Cashcaval" \
      org.opencontainers.image.description="The cashcaval.cvjd.me website"
COPY conf.d/default.conf /etc/nginx/conf.d/default.conf
COPY content/ /srv/content/
HEALTHCHECK --interval=1m --timeout=5s --start-period=30s --start-interval=1s \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/eb/ip || exit 1
