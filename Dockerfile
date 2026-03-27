FROM node:trixie

ARG TZ=America/Los_Angeles

ENV DEBIAN_FRONTEND=noninteractive \
    PATH=/home/node/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    TZ="${TZ}" \
    SHELL=/bin/bash

ENV PROXY_HOST=host.containers.internal \
    PROXY_PORT=50834 \
    NO_PROXY=127.0.0.1,localhost,.local,host.containers.internal

ENV HTTP_PROXY=http://${PROXY_HOST}:${PROXY_PORT} \
    HTTPS_PROXY=${HTTP_PROXY} \
    ALL_PROXY=${HTTP_PROXY}

ENV http_proxy=${HTTP_PROXY} \
    https_proxy=${HTTPS_PROXY} \
    all_proxy=${ALL_PROXY} \
    no_proxy=${NO_PROXY}

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    cmake \
    curl \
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
 && dpkg-reconfigure -f noninteractive tzdata \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir --break-system-packages langfuse "httpx[socks]"

RUN echo 'node ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/node

RUN mkdir -p /workspace /home/node/.claude \
 && chown -R node:node /home/node

USER node

RUN curl -fsSL https://claude.ai/install.sh | bash \
 && claude --version

USER root

RUN ln -sf /home/node/.local/bin/claude /usr/local/bin/claude

RUN infocmp xterm-256color \
      | sed 's|smcup=[^,]*,||g; s|rmcup=[^,]*,||g; s|^xterm-256color|xterm-256color-noalt|' \
      | tic -x - \
 && infocmp xterm-256color-noalt >/dev/null 2>&1

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
