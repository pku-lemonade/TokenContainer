FROM node:trixie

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
    TZ="${TZ}" \
    SHELL=/bin/bash

RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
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

RUN mkdir -p /workspace /state \
 && rm -rf /root/.claude /root/.claude.json \
 && ln -s /state/.claude /root/.claude \
 && ln -s /state/.claude.json /root/.claude.json

RUN HTTP_PROXY="${HTTP_PROXY}" \
    HTTPS_PROXY="${HTTPS_PROXY}" \
    ALL_PROXY="${ALL_PROXY}" \
    NO_PROXY="${NO_PROXY}" \
    http_proxy="${http_proxy}" \
    https_proxy="${https_proxy}" \
    all_proxy="${all_proxy}" \
    no_proxy="${no_proxy}" \
    npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
 && claude --version

WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash"]
