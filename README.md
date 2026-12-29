# gw-ai-app-sec-lab

The lab container for **CSCI 4907/6907 AI Applications Security** at The George Washington University.

It holds everything the labs need except the model: Python 3.12, Jupyter, the lab's Python packages, Node.js, promptfoo, and Claude Code, all at pinned versions. The model runs in [Ollama](https://ollama.com) on your own computer, so it can use your GPU; the container reaches it through `OLLAMA_HOST`.

```
docker pull ghcr.io/gw-ai-app-security/gw-ai-app-sec-lab:1.1
```

You normally don't run this yourself: each lab folder has a `.devcontainer/devcontainer.json` that VS Code uses to open the lab inside this container (*Reopen in Container*).

## What's inside

| Component | Version |
|---|---|
| Base | `mcr.microsoft.com/devcontainers/python:1-3.12-bookworm` (pinned by digest) |
| Python packages | [`requirements.lock`](requirements.lock), from [`requirements.in`](requirements.in) |
| uv | 0.14.0 |
| Node.js | 26.15.1 |
| promptfoo | 0.128.0 |
| Claude Code | 2.1.352 (auto-update off) |
| code-server (VS Code in the browser) | 4.151.0, with Open VSX extensions Claude Code 2.1.358, Python 2026.14.0, Jupyter 2025.9.1 |

Course commands, in [`bin/`](bin/):

- `course-setup-claude`: stores your GW AI gateway keys for Claude Code, on a Docker volume outside your lab folder. Keys are never printed.
- `course-check`: checks the packages, the connection to Ollama on your computer, Claude Code, and whether your keys are set.
- `course-claude-usage`: measures the tokens and cost of one Claude Code task with each model.
- `course-vscode-web`: starts VS Code in the browser (code-server) on port 8080, with the password from `$PASSWORD` or a random one it prints. The labs' `open-vscode-web` launchers start it for you.

No keys, models, or course solutions are in this image.

## Without the container (Windows, no admin)

`windows/course-setup-windows.ps1` sets up the same environment directly on a Windows account, for computers where Docker and WSL2 aren't available (such as GW lab computers): Python 3.12 with this image's `requirements.lock`, Ollama, Claude Code at the image's version, a portable course VS Code (`gw-lab\vscode`, with its own settings: Copilot and built-in AI off, autosave, the course Python; the student's own VS Code is untouched), the extensions, a desktop shortcut, and the gateway keys. It also installs `course-check`, `course-setup-claude` and `course-code` as commands. Keep its version numbers in step with the Dockerfile when the image changes.

## Maintaining it

- **Change a Python package:** edit `requirements.in`, then regenerate the lock for both chip types:
  ```
  uv pip compile requirements.in --universal --python-version 3.12 --generate-hashes -o requirements.lock
  ```
- **Change another version:** edit the `ARG` lines in the `Dockerfile`.
- **Publish:** push a version tag (`git tag v1.1.0 && git push --tags`). GitHub Actions builds for Intel/AMD and Apple Silicon, each on a native runner (no emulation), smoke-tests both, and publishes `1.1.0`, `1.1`, `1`, and `latest` to ghcr.io. Pull requests and pushes to `main` only build and test.
- Labs pin a minor version (`:1.1`): a patch release (1.1.x) reaches students on their next pull or rebuild, while a new minor version reaches them only when a lab's `devcontainer.json` and launchers name it.
