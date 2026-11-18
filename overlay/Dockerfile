# Hardened build of openhop_repeater.
#
# Mirrors upstream's `dockerfile` (reviewed copy: overlay/upstream-dockerfile.reviewed)
# with these differences:
#   * multi-stage: compilers, -dev headers, swig and git stay in the wheel-build stage
#     and are not shipped in the final image
#   * Debian 13 (trixie) base instead of Debian 12 (bookworm), plus `apt-get upgrade`
#   * yq built from source with a current Go toolchain instead of the 2023 release binary
# User/group IDs, directories, copied files, entrypoint and the ~/.local pip layout
# are identical, so existing volumes and runtime plugin/sensor installs keep working.

ARG PYTHON_IMAGE=python:3.12-slim-trixie
ARG GO_IMAGE=golang:1.27-alpine

# --- yq (used by docker-entrypoint.sh to merge new config defaults) -----------------
FROM --platform=$BUILDPLATFORM ${GO_IMAGE} AS yq-build
ARG TARGETOS
ARG TARGETARCH
ARG YQ_VERSION
ENV CGO_ENABLED=0 GOTOOLCHAIN=local
COPY hardening/ /hardening/
RUN set -eux; \
    apk add --no-cache git; \
    git clone --depth 1 --branch "$YQ_VERSION" https://github.com/mikefarah/yq.git /src; \
    cd /src; \
    sh /hardening/go-bump.sh /hardening/go-bumps.txt; \
    GOOS="$TARGETOS" GOARCH="$TARGETARCH" go build -trimpath -ldflags "-s -w" -o /out/yq .; \
    go version -m /out/yq | head -n 3

# --- Python wheels (everything that needs a compiler is built here) -----------------
FROM ${PYTHON_IMAGE} AS wheel-build
ARG PACKAGE_VERSION
ENV SETUPTOOLS_SCM_PRETEND_VERSION_FOR_OPENHOP_REPEATER=${PACKAGE_VERSION} \
    PIP_DISABLE_PIP_VERSION_CHECK=1
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential pkg-config libffi-dev librrd-dev libusb-1.0-0-dev swig git; \
    rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY repeater ./repeater
COPY pyproject.toml config.yaml.example radio-presets.json radio-settings.json ./
COPY hardening/constraints.txt /hardening/constraints.txt
# constraints.txt caps each dependency below the next major version upstream shipped.
RUN pip wheel --no-cache-dir --wheel-dir /wheels -c /hardening/constraints.txt ".[rrd]"

# --- runtime --------------------------------------------------------------------------
FROM ${PYTHON_IMAGE}

ARG PACKAGE_VERSION
ARG USER=repeater
ARG GROUP=repeater
ARG PUID=15888
ARG PGID=15888
ARG DIALOUT_GID=20
ARG GPIO_GID=986
ARG SPI_GID=989

ENV INSTALL_DIR=/opt/openhop_repeater \
    CONFIG_DIR=/etc/openhop_repeater \
    DATA_DIR=/var/lib/openhop_repeater \
    HOME_DIR=/home/${USER} \
    PATH=/home/${USER}/.local/bin:${PATH} \
    PYTHONUNBUFFERED=1 \
    SETUPTOOLS_SCM_PRETEND_VERSION_FOR_OPENHOP_REPEATER=${PACKAGE_VERSION} \
    PUID=${PUID} \
    PGID=${PGID} \
    DIALOUT_GID=${DIALOUT_GID} \
    GPIO_GID=${GPIO_GID} \
    SPI_GID=${SPI_GID}

# Runtime libraries only: upstream's non-build packages minus wget (unused by the app,
# unfixed CVEs) plus the rrd runtime library.
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        tini jq ca-certificates libusb-1.0-0 librrd8t64 libffi8; \
    rm -rf /var/lib/apt/lists/*; \
    pip install --no-cache-dir --upgrade pip

COPY --from=yq-build /out/yq /usr/local/bin/yq

RUN groupadd --gid "$PGID" "$GROUP" \
    && (getent group dialout >/dev/null || groupadd --gid "$DIALOUT_GID" dialout) \
    && groupadd --gid "$GPIO_GID" gpio \
    && groupadd --gid "$SPI_GID" spi \
    && useradd --uid "$PUID" --gid "$PGID" --home-dir "$HOME_DIR" --create-home --shell /usr/bin/bash "$USER" \
    && usermod -a -G dialout,gpio,spi "$USER"

RUN mkdir -p ${INSTALL_DIR} ${CONFIG_DIR} ${DATA_DIR} \
    && chown -R "$USER":"$GROUP" ${INSTALL_DIR} ${CONFIG_DIR} ${DATA_DIR} ${HOME_DIR}

WORKDIR ${INSTALL_DIR}

COPY repeater ./repeater
COPY pyproject.toml .
COPY config.yaml.example .
COPY radio-presets.json .
COPY radio-settings.json .
COPY --chmod=755 docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

USER ${USER}

# Same result as upstream's `pip install ".[rrd]"` as the unprivileged user (lands in
# ~/.local), but from prebuilt wheels so no compiler is needed in this image.
RUN --mount=type=bind,from=wheel-build,source=/wheels,target=/wheels \
    pip install --no-cache-dir --user --no-index --find-links /wheels "openhop_repeater[rrd]"

ARG HARDENED_VERSION=unknown
ARG HARDENED_SOURCE=unknown
LABEL org.opencontainers.image.source="https://github.com/openhop-dev/openhop_repeater" \
      org.opencontainers.image.version=$HARDENED_VERSION \
      org.openhop-hardened.source=$HARDENED_SOURCE \
      org.openhop-hardened.upstream-version=$PACKAGE_VERSION

EXPOSE 8000

# Upstream's image has no health check. The image has no curl or wget, so Python asks the
# stats web server for its front page.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["python3", "-c", "import urllib.request as u; u.urlopen('http://127.0.0.1:8000/', timeout=4)"]

ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/docker-entrypoint.sh"]
