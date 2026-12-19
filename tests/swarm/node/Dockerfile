# A swarm node: a distribution's image with its own iptables and iproute2, Docker Engine's static
# build, and node-init, which starts dockerd when RunCVM boots the image as a VM.
#
# Build arguments (tests/swarm/run passes them from tests/swarm/versions):
# - BASE: the distribution's image, by tag and digest;
# - FETCH: an image, by tag and digest, to download Docker's static build in;
# - DOCKER_VERSION and DOCKER_SHA256: the static build and its archive's SHA-256.

ARG BASE
ARG FETCH

FROM ${FETCH} AS docker-static
ARG DOCKER_VERSION
ARG DOCKER_SHA256
RUN wget -q -O /tmp/docker.tgz \
      "https://download.docker.com/linux/static/stable/$(uname -m)/docker-${DOCKER_VERSION}.tgz" && \
    echo "${DOCKER_SHA256}  /tmp/docker.tgz" | sha256sum -c - && \
    tar -xzf /tmp/docker.tgz -C /tmp && \
    rm /tmp/docker.tgz

FROM ${BASE}
COPY install-packages /usr/local/sbin/
RUN /usr/local/sbin/install-packages
COPY --from=docker-static /tmp/docker/ /usr/local/bin/
COPY node-init /usr/local/sbin/
ENTRYPOINT ["/usr/local/sbin/node-init"]
