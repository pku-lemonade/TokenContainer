FROM node:trixie

ARG TZ=America/Los_Angeles

ENV DEBIAN_FRONTEND=noninteractive \
    PATH=/home/node/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    TZ="${TZ}" \
    SHELL=/bin/bash

# Proxy: both UPPER_CASE (standard) and lower_case (curl, wget, Python requests)
# variants are needed because different tools check different cases.
ENV PROXY_HOST=host.containers.internal \
    PROXY_PORT=50834 \
    NO_PROXY=127.0.0.1,localhost,.local,host.containers.internal

ENV HTTP_PROXY=http://${PROXY_HOST}:${PROXY_PORT}

ENV HTTPS_PROXY=${HTTP_PROXY}

ENV ALL_PROXY=${HTTP_PROXY}

ENV http_proxy=${HTTP_PROXY} \
    https_proxy=${HTTPS_PROXY} \
    all_proxy=${ALL_PROXY} \
    no_proxy=${NO_PROXY}

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    cmake \
    curl \
    gh \
    git \
    jq \
    less \
    openssh-client \
    procps \
    python3 \
    python3-pip \
    ripgrep \
    sudo \
    tini \
    tzdata \
    unzip \
    vim \
    wget \
 && ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime \
 && echo "${TZ}" > /etc/timezone \
 && rm -rf /var/lib/apt/lists/*

# Optional observability (langfuse) and SOCKS proxy support (httpx).
# Pin to specific versions if reproducible builds are needed.
RUN pip install --no-cache-dir --break-system-packages langfuse "httpx[socks]"

# Full sudo required for package installation and system configuration inside container.
RUN echo 'node ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/node

COPY lib/container-scripts/ /usr/local/lib/lemon/

RUN mkdir -p /workspace /home/node/.claude \
 && chown -R node:node /home/node

USER node

RUN curl -fsSL https://claude.ai/install.sh | bash \
 && claude --version

USER root

# Create a "noalt" terminal variant that strips smcup/rmcup (alternate screen
# buffer switching). This preserves session output in the terminal scrollback
# when Claude Code exits.
RUN infocmp xterm-256color \
      | sed 's|smcup=[^,]*,||g; s|rmcup=[^,]*,||g; s|^xterm-256color|xterm-256color-noalt|' \
      | tic -x - \
 && infocmp xterm-256color-noalt >/dev/null 2>&1

USER node

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
