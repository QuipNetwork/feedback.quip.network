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
ARG FRONT_IMAGE=registry.gitlab.com/quip-infra/flux-tls-front:rsa-3fa75ad@sha256:24da3cfcd9418f7cdd0bb344a4ef1adb9f4e3e536d72e8571898554d0f74a107
ARG APP_IMAGE=registry.gitlab.com/quip.network/feedback.quip.network:quackback-0.16.0-bun1.4.4-92fadfe-amd64@sha256:0992e4ede9f213b267165f41784ba876d7c398db5f96d920e9768154d00c8d06
FROM ${FRONT_IMAGE} AS front

FROM ${APP_IMAGE}
USER root
# Alpine's nginx for the front. The checks fail the build unless it is linked against
# OpenSSL 3.5 or newer (ML-KEM) and accepts `resolve` on an upstream server (1.27.3+).
# The last check: Alpine 3.22's nginx is at least 1.28.3-r10, the release with every 2026 fix in
# Alpine's security database (the 11-18 release and CVE-2026-132779).
RUN apk add --no-cache nginx openssl curl bind-tools gettext-envsubst su-exec \
 && nginx -V 2>&1 | grep -Eq '^built with OpenSSL (3\.([5-9]|[1-9][0-9])|[4-9])\.' \
 && printf 'events {}\nhttp { resolver 127.0.0.11; upstream u { zone u 64k; server 127.0.0.1:1 resolve; } }\n' > /tmp/front-check.conf \
 && nginx -t -q -c /tmp/front-check.conf && rm /tmp/front-check.conf \
 && [ "$(apk version -t "$(apk list --installed nginx | cut -d' ' -f1 | sed 's/^nginx-//')" 1.28.3-r10)" != '<' ] \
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
