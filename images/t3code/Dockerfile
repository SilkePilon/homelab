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

# Only the bootstrapper: on a fresh volume t3-entrypoint uses it to download
# the newest build on $T3_CHANNEL to the PVC. From then on T3 updates itself,
# triggered from any paired client.
# renovate: datasource=npm depName=t3
ARG T3_VERSION=0.1.15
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

# Claude Code is not baked in. A root-owned copy here would be the one T3
# finds first and tries to update, which fails. t3-entrypoint installs it
# into ~/.local on the PVC instead.
RUN npm install -g \
      "t3@${T3_VERSION}" \
      "bun@${BUN_VERSION}" \
    && npm cache clean --force

# T3 builds its PATH from a login shell (bash -l), and Debian's /etc/profile
# resets PATH, dropping ~/.local/bin. Put it back first, so T3 finds and
# updates the provider CLIs on the PVC rather than anything in /usr/local.
RUN printf '%s\n' \
      'case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac' \
      'export PATH' > /etc/profile.d/home-local-bin.sh

# Claude Code's own updater stays off: T3 updates it (Update everything, or
# the provider's update button), so the version only moves when asked.
ENV DISABLE_AUTOUPDATER=1 \
    # Global npm installs (Claude Code, other provider CLIs, whatever an
    # agent installs) land on the PVC, where the server can update them.
    NPM_CONFIG_PREFIX=/home/node/.local \
    PATH=/home/node/.local/bin:$PATH \
    # The service launcher starts `t3 serve` with no flags.
    T3CODE_HOST=0.0.0.0 \
    T3CODE_PORT=3773 \
    T3CODE_HOME=/home/node/.t3

COPY t3-entrypoint.sh /usr/local/bin/t3-entrypoint

USER node
WORKDIR /home/node

EXPOSE 3773

# tini reaps the agent, shell and build processes T3 spawns and forwards
# SIGTERM to the service launcher, which stops the server cleanly.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["t3-entrypoint"]
