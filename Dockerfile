FROM node:trixie

ARG TZ=America/Los_Angeles
ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG ALL_PROXY
ARG NO_PROXY
ARG http_proxy
ARG https_proxy
ARG all_proxy
ARG no_proxy

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TZ="${TZ}" \
    SHELL=/bin/bash

RUN apt-get -o Acquire::Retries=5 update && apt-get -o Acquire::Retries=5 install -y --no-install-recommends \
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
 && apt-get -o Acquire::Retries=5 update \
 && apt-get -o Acquire::Retries=5 install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir --break-system-packages langfuse "httpx[socks]"

RUN echo 'node ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/node

RUN mkdir -p /workspace /home/node/.claude \
 && touch /home/node/.claude.json \
 && chown -R node:node /home/node

RUN npm install -g @anthropic-ai/claude-code && claude --version

RUN infocmp xterm-256color \
      | sed 's|smcup=[^,]*,||g; s|rmcup=[^,]*,||g; s|^xterm-256color|xterm-256color-noalt|' \
      | tic -x - \
 && infocmp xterm-256color-noalt >/dev/null 2>&1

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
