FROM node:trixie AS base

ARG TZ=America/Los_Angeles

ENV DEBIAN_FRONTEND=noninteractive \
    PATH=/home/node/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    TZ="${TZ}" \
    SHELL=/bin/bash \
    NPM_CONFIG_PREFIX=/home/node/.local \
    NPM_CONFIG_UPDATE_NOTIFIER=false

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

COPY --chmod=0755 docker/install-apt-packages.sh /usr/local/bin/install-apt-packages
COPY docker/apt/base.txt /tmp/apt/base.txt
RUN install-apt-packages /tmp/apt/base.txt \
 && ln -snf "/usr/share/zoneinfo/${TZ}" /etc/localtime \
 && echo "${TZ}" > /etc/timezone

# Optional observability (langfuse) and SOCKS proxy support (httpx).
# Pin to specific versions if reproducible builds are needed.
RUN pip install --no-cache-dir --break-system-packages langfuse "httpx[socks]"

# Full sudo required for package installation and system configuration inside container.
RUN echo 'node ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/node

COPY lib/container-scripts/ /usr/local/lib/lemon/

RUN mkdir -p /workspace /home/node/.claude /home/node/.local/lib/node_modules \
 && chown -R node:node /home/node

USER node

RUN curl -fsSL https://claude.ai/install.sh | bash \
 && claude --version

RUN npm install -g @openai/codex@latest

USER node

RUN codex --version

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

FROM base AS pdf

USER root
COPY docker/apt/pdf.txt /tmp/apt/pdf.txt
RUN install-apt-packages /tmp/apt/pdf.txt

USER node

FROM pdf AS tex-debian

USER root
COPY docker/apt/tex-debian.txt /tmp/apt/tex-debian.txt
RUN install-apt-packages /tmp/apt/tex-debian.txt

USER node

FROM tex-debian AS full

USER root
COPY docker/apt/cli.txt /tmp/apt/cli.txt
RUN install-apt-packages /tmp/apt/cli.txt

COPY docker/apt/containers.txt /tmp/apt/containers.txt
RUN install-apt-packages /tmp/apt/containers.txt

COPY docker/apt/diagrams.txt /tmp/apt/diagrams.txt
RUN install-apt-packages /tmp/apt/diagrams.txt

COPY docker/apt/hdl-debug.txt /tmp/apt/hdl-debug.txt
RUN install-apt-packages /tmp/apt/hdl-debug.txt

USER node
