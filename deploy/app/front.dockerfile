# syntax=docker/dockerfile:1
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The live Quackback app image plus flux-tls-front (embedded): TLS with post-quantum key
# exchange for feedback.quip.network on the app's own node, without Flux's load balancer.
#
# A thin layer on the exact image Flux runs, so the Flux update is soft: a new repotag, ports
# 443/80 added, two token settings. A new component would force a hard redeploy, and that
# wipes Postgres. The front runs its own nginx on 443/80 and forwards to Quackback on
# 127.0.0.1:3000. See flux-tls-front's README, "Inside an existing component".
#
# The image ran as `quackback`. The front needs root for 443/80 and the certificate, so this
# layer runs as root and front-wrap starts Quackback as `quackback` again (su-exec). HOME is
# set to quackback's own, because su-exec keeps root's.
#
# Rebuild this layer whenever the app image is rebuilt: bump APP_IMAGE to the new one.
#
# Build (amd64, like every Flux image), from an empty context:
#   BUILDX_BUILDER=default docker build --platform linux/amd64 --provenance=false --sbom=false \
#     -f deploy/app/front.dockerfile -t <registry>:<app tag>-front <empty dir>
ARG FRONT_IMAGE=registry.gitlab.com/quip-infra/flux-tls-front:go1275-be78de4@sha256:6567a2a9a00db532b0f313a364660e9ea6f25f5b315368d2a44817d8ba8325c2
ARG APP_IMAGE=registry.gitlab.com/quip.network/feedback.quip.network:quackback-0.16.0-bun1.4.4-92fadfe-amd64@sha256:0992e4ede9f213b267165f41784ba876d7c398db5f96d920e9768154d00c8d06
FROM ${FRONT_IMAGE} AS front

FROM ${APP_IMAGE}
USER root
# nginx for the front comes from nginx.org's own Alpine repository (stable line): Alpine 3.22
# ships 1.28.3, with none of the six fixes of 2026-12-09. The signing key must match the
# one the official nginx image pins (NGINX_SIGNER_SHA512), or the build fails. The checks fail
# the build unless nginx is linked against OpenSSL 3.5 or newer (ML-KEM), accepts `resolve`
# on an upstream server (1.27.3+), and is at least NGINX_PKG.
ARG NGINX_PKG=1.30.9-r1
ARG NGINX_SIGNER_SHA512=e09fa32f0a0eab2b879ccbbc4d0e4fb9751486eedda75e35fac65802cc9faa266425edf83e261137a2f4d16281ce2c1a5f4502930fe75154723da014214f0655
RUN apk add --no-cache curl \
 && curl -fsS -o /etc/apk/keys/nginx_signing.rsa.pub https://nginx.org/keys/nginx_signing.rsa.pub \
 && echo "$NGINX_SIGNER_SHA512 */etc/apk/keys/nginx_signing.rsa.pub" | sha512sum -c - \
 && echo "@nginx https://nginx.org/packages/alpine/v$(cut -d. -f1,2 /etc/alpine-release)/main" >> /etc/apk/repositories \
 && apk add --no-cache "nginx@nginx=$NGINX_PKG" openssl bind-tools gettext-envsubst su-exec \
 && nginx -V 2>&1 | grep -Eq '^built with OpenSSL (3\.([5-9]|[1-9][0-9])|[4-9])\.' \
 && printf 'events {}\nhttp { resolver 127.0.0.11; upstream u { zone u 64k; server 127.0.0.1:1 resolve; } }\n' > /tmp/front-check.conf \
 && nginx -t -q -c /tmp/front-check.conf && rm /tmp/front-check.conf \
 && [ "$(apk version -t "$(apk list --installed nginx | cut -d' ' -f1 | sed 's/^nginx-//')" "$NGINX_PKG")" != '<' ] \
 && [ "$(getent passwd quackback | cut -d: -f6)" = /home/quackback ]
COPY --from=front /usr/local/bin/certifier /usr/local/bin/certifier
COPY --from=front /usr/local/lib/front/ /usr/local/lib/front/
COPY --from=front /etc/nginx/front-templates/ /etc/nginx/front-templates/
COPY --from=front /usr/local/bin/front-embedded /usr/local/bin/front-wrap /usr/local/bin/
# CERT_DIR sits inside the app's containerData (/tmp), so the certificate survives a restart.
ENV FRONT_NAME=feedback.quip.network \
    FRONT_UPSTREAM=127.0.0.1:3000 \
    FRONT_FDM_HOST=quipfeedback.app.runonflux.io \
    CERT_DIR=/tmp/flux-tls-front \
    FDC_BASE=https://dns-controller.quip.network:8445 \
    CERTIFIER_HOSTNAME=certifier.quip.network:9443 \
    FRONT_APP_USER=quackback \
    HOME=/home/quackback
EXPOSE 443 80
ENTRYPOINT ["/usr/local/bin/front-wrap", "./docker-entrypoint.sh"]
