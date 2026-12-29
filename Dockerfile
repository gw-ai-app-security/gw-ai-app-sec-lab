# gw-ai-app-sec-lab: the lab container for CSCI 4907/6907 AI Applications Security (GW).
#
# Everything a lab needs except the model: Python, Jupyter, the lab packages, Node,
# promptfoo, Claude Code, and code-server (VS Code in the browser). The model runs in
# Ollama on the student's own computer, so it can use their GPU; the container reaches
# it through OLLAMA_HOST.
#
# Every version is pinned, so every student gets the same environment all term.
# Build locally:  docker build -t gw-ai-app-sec-lab .

# Microsoft's dev-container Python 3.12 image (Debian bookworm, non-root "vscode" user),
# pinned by digest.
FROM mcr.microsoft.com/devcontainers/python:1-3.12-bookworm@sha256:4c12f5b63120240d923320ddc16fb8a386d4a5e35236f3d0b6e5c2c170355041

ARG UV_VERSION=0.14.0
ARG NODE_VERSION=26.15.1
ARG PROMPTFOO_VERSION=0.128.0
ARG CLAUDE_CODE_VERSION=2.1.352
ARG CODE_SERVER_VERSION=4.151.0
# Extensions for code-server, from Open VSX.
ARG EXT_CLAUDE_CODE=2.1.358
ARG EXT_PYTHON=2026.14.0
ARG EXT_JUPYTER=2025.9.1

# uv, the Python package installer the labs use.
COPY --from=ghcr.io/astral-sh/uv:0.14.0 /uv /uvx /usr/local/bin/

# Node.js (for promptfoo, MCP tools and other JavaScript tooling).
RUN arch="$(dpkg --print-architecture)"; \
    case "$arch" in amd64) node_arch=x64 ;; arm64) node_arch=arm64 ;; *) echo "unsupported: $arch"; exit 1 ;; esac; \
    curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${node_arch}.tar.xz" \
      | tar -xJ -C /usr/local --strip-components=1 --exclude CHANGELOG.md --exclude LICENSE --exclude README.md \
    && node --version && npm --version

# promptfoo (testing LLM apps against attack and regression suites).
RUN npm install -g "promptfoo@${PROMPTFOO_VERSION}" && npm cache clean --force

# Python packages, installed from the lock file with checksums.
COPY requirements.lock /tmp/requirements.lock
RUN uv pip install --system --no-cache --require-hashes -r /tmp/requirements.lock && rm /tmp/requirements.lock

# code-server: VS Code in the browser, for students who use the lab from a browser instead
# of desktop VS Code (bin/course-vscode-web starts it).
RUN arch="$(dpkg --print-architecture)"; \
    curl -fsSL "https://github.com/coder/code-server/releases/download/v${CODE_SERVER_VERSION}/code-server-${CODE_SERVER_VERSION}-linux-${arch}.tar.gz" \
      | tar -xz -C /usr/local/lib \
    && mv "/usr/local/lib/code-server-${CODE_SERVER_VERSION}-linux-${arch}" /usr/local/lib/code-server \
    && ln -s /usr/local/lib/code-server/bin/code-server /usr/local/bin/code-server \
    && code-server --version

# JupyterLab: autosave every 10 seconds (its default is 2 minutes).
COPY jupyterlab-overrides.json /usr/local/share/jupyter/lab/settings/overrides.json

USER vscode

# code-server's extensions and settings (the same settings as the labs' .devcontainer).
COPY --chown=vscode:vscode code-server-settings.json /home/vscode/.local/share/code-server/User/settings.json
RUN code-server --install-extension "anthropic.claude-code@${EXT_CLAUDE_CODE}" \
    && code-server --install-extension "ms-python.python@${EXT_PYTHON}" \
    && code-server --install-extension "ms-toolsai.jupyter@${EXT_JUPYTER}" \
    && code-server --list-extensions --show-versions \
    && rm -rf /home/vscode/.local/share/code-server/CachedExtensionVSIXs

# Claude Code, a pinned version, with auto-update off.
RUN curl -fsSL https://claude.ai/install.sh | bash -s "${CLAUDE_CODE_VERSION}"
ENV PATH="/home/vscode/.local/bin:${PATH}" \
    DISABLE_AUTOUPDATER=1 \
    CLAUDE_CONFIG_DIR=/home/vscode/.claude \
    OLLAMA_HOST=http://host.docker.internal:11434

# Course helper commands: course-setup-claude, course-check, course-claude-usage,
# course-vscode-web.
COPY --chown=vscode:vscode --chmod=755 bin/ /home/vscode/.local/bin/

WORKDIR /home/vscode

LABEL org.opencontainers.image.title="gw-ai-app-sec-lab" \
      org.opencontainers.image.description="Lab container for CSCI 4907/6907 AI Applications Security at GW" \
      org.opencontainers.image.source="https://github.com/gw-ai-app-security/gw-ai-app-sec-lab"
