# ─────────────────────────────────────────────────────────────────────────────
# ghcr.io/silkepilon/t3code — a headless T3 Code server with Claude Code and a
# general dev toolchain, so agents can clone, build, test and open PRs.
#
# Built by .github/workflows/t3code-image.yaml on every push that touches this
# directory. Deployed by apps/tools/t3code/.
#
# $HOME (/home/node) is a Longhorn PVC at runtime, which hides anything the
# image puts there. So every tool is installed system-wide, and only state
# (logins, repos, T3 userdata) lives in $HOME.
# ─────────────────────────────────────────────────────────────────────────────
FROM node:26-bookworm

# Only the bootstrapper. t3-supervisor.sh runs the newest build on
# $T3_CHANNEL from the PVC and keeps it updated; this one runs only if the
# registry is unreachable on a fresh volume.
# renovate: datasource=npm depName=t3
ARG T3_VERSION=0.1.13
# Also a fallback only: t3-supervisor installs the newest Claude Code on
# $CLAUDE_CHANNEL to the PVC and puts it first in PATH.
# renovate: datasource=npm depName=@anthropic-ai/claude-code
ARG CLAUDE_CODE_VERSION=2.1.334
# renovate: datasource=npm depName=bun
ARG BUN_VERSION=1.4.5

# gh comes from GitHub's own apt repo; Debian's package lags by years.
RUN set -eux; \
    install -d -m 0755 /etc/apt/keyrings; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      build-essential gh git jq less openssh-client python3 python3-pip \
      python3-venv ripgrep tini unzip vim-tiny zip; \
    rm -rf /var/lib/apt/lists/*

RUN npm install -g \
      "t3@${T3_VERSION}" \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
      "bun@${BUN_VERSION}" \
    && npm cache clean --force

# Claude Code's own updater stays off: this copy is root-owned under
# /usr/local, and t3-supervisor keeps the PVC copy current instead.
ENV DISABLE_AUTOUPDATER=1 \
    # Tools an agent installs with `npm i -g` / `pip install --user` land on
    # the PVC and survive restarts.
    NPM_CONFIG_PREFIX=/home/node/.local \
    PATH=/home/node/.local/bin:$PATH

COPY t3-supervisor.sh /usr/local/bin/t3-supervisor

USER node
WORKDIR /home/node

EXPOSE 3773

# tini reaps the agent, shell and build processes T3 spawns and forwards
# SIGTERM so the server shuts down cleanly on pod stop.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["t3-supervisor"]
