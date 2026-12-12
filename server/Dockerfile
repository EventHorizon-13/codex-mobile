# Build context: a private directory containing only Dockerfile and verified
# native Linux binaries at amd64/codex-mobile-server and arm64/codex-mobile-server.
FROM ubuntu:24.04
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && groupadd -g 10001 bridge && useradd -m -u 10001 -g 10001 -s /usr/sbin/nologin bridge
COPY --chmod=0755 ${TARGETARCH}/codex-mobile-server /usr/local/bin/codex-mobile-server
USER 10001:10001
WORKDIR /home/bridge
ENV HOME=/home/bridge CODEX_HOME=/home/bridge/.codex
ENTRYPOINT ["/usr/local/bin/codex-mobile-server"]
CMD ["/run/bridge/owner.sha256", "4501", "/usr/local/bin/codex"]
