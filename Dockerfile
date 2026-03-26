FROM node:22-trixie

ARG TZ=America/Los_Angeles
ARG CLAUDE_CODE_VERSION=latest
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
    ncurses-term \
    openssh-client \
    procps \
    python3 \
    python3-pip \
    ripgrep \
    tini \
    tzdata \
    unzip \
    vim \
 && ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime \
 && echo "${TZ}" > /etc/timezone \
 && dpkg-reconfigure -f noninteractive tzdata \
 && rm -rf /var/lib/apt/lists/*

RUN pip install --no-cache-dir --break-system-packages langfuse "httpx[socks]"

RUN mkdir -p /workspace /home/node/.claude \
 && touch /home/node/.claude.json \
 && chown -R node:node /home/node

RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
 && claude --version

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
