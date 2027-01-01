FROM ubuntu:22.04

LABEL maintainer="OpenWrt Builder"

# -----------------------------------------------------------------------------
# Install build dependencies
# -----------------------------------------------------------------------------

COPY devenv/dependencies.sh /install_dependencies

RUN chmod +x /install_dependencies && \
    /install_dependencies && \
    rm -f /install_dependencies

# -----------------------------------------------------------------------------
# Preinstalled Go bootstrap (matches OpenWrt's golang-bootstrap 1.24.13)
# -----------------------------------------------------------------------------

ARG GO_BOOTSTRAP_VERSION=1.24.13
ARG GO_BOOTSTRAP_SHA256=1fc94b57134d51669c72173ad5d49fd62afb0f1db9bf3f798fd98ee423f8d730

RUN wget -q -O /tmp/go.tar.gz \
        "https://go.dev/dl/go${GO_BOOTSTRAP_VERSION}.linux-amd64.tar.gz" && \
    echo "${GO_BOOTSTRAP_SHA256}  /tmp/go.tar.gz" | sha256sum -c - && \
    tar -C /usr/local -xzf /tmp/go.tar.gz && \
    rm -f /tmp/go.tar.gz

# -----------------------------------------------------------------------------
# Create a non-root user matching the host UID/GID
# -----------------------------------------------------------------------------

ARG UID=1000
ARG GID=1000

RUN if ! getent group ${GID} >/dev/null; then \
        groupadd -g ${GID} builder; \
    fi && \
    if ! getent passwd ${UID} >/dev/null; then \
        useradd -m -u ${UID} -g ${GID} -G sudo builder; \
    fi && \
    echo '%sudo ALL=(ALL) NOPASSWD:ALL' >> /etc/sudoers

USER builder

# -----------------------------------------------------------------------------
# Default working directory
# -----------------------------------------------------------------------------

WORKDIR /repo/openwrt

CMD ["/bin/bash"]
