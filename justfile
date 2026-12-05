set shell := ["bash", "-cu"]
set windows-shell := ["powershell.exe", "-NoLogo", "-Command"]
set dotenv-load := true
set dotenv-filename := ".env"

# ============================================================================
# Variables
# ============================================================================

# Colors
GREEN := `printf '\033[0;32m'`
YELLOW := `printf '\033[0;33m'`
CYAN := `printf '\033[0;36m'`
NC := `printf '\033[0m'`

PACKAGE_PROJECTS := "."
# Extra flags for `uv sync` (CI and the Dockerfile set UV_SYNC_FLAGS=--locked ...)
UV_SYNC_FLAGS := env_var_or_default("UV_SYNC_FLAGS", "")
CONTAINER_NAME := "stremio-addon-python-template"
PORT := env_var_or_default("PORT", "7000")

# ============================================================================
# Help
# ============================================================================

# Show the available recipes (default recipe)
[group('help')]
default:
    @just --list

alias help := default
alias all := default

# ============================================================================
# Setup
# ============================================================================

# Install quality and docs tools without application dependencies
[group('setup')]
install-tools flags=UV_SYNC_FLAGS:
    @uv sync --only-group dev --only-group docs {{flags}}

# Install release tools without application dependencies
[group('setup')]
install-release flags=UV_SYNC_FLAGS:
    @uv sync --only-group dev {{flags}}

# Install uv
[group('setup')]
[unix]
install-uv:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "{{CYAN}}=========> installing uv {{NC}}" >&2
    if command -v uv >/dev/null 2>&1; then
        echo "{{GREEN}}uv exists at $(command -v uv) {{NC}}"
        uv --version
    else
        echo "{{YELLOW}}Installing uv{{NC}}"
        curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR="$HOME/.local/bin" sh
    fi
    echo "{{GREEN}}install-uv complete{{NC}}" >&2

# Install uv
[group('setup')]
[windows]
install-uv:
    $ErrorActionPreference = 'Stop'; \
    $uv = Get-Command uv -ErrorAction SilentlyContinue; \
    if ($uv) { Write-Host 'uv exists at' $uv.Source -ForegroundColor Green; uv --version } \
    else { Write-Host 'Installing uv' -ForegroundColor Yellow; irm https://astral.sh/uv/install.ps1 | iex }

# Explicitly update an existing uv installation
[group('setup')]
update-uv:
    @uv self update

# Install all dev dependencies
[group('setup')]
install-dev flags=UV_SYNC_FLAGS:
    @echo "{{CYAN}}=========> install-dev...{{NC}}" >&2
    @echo "{{YELLOW}}=========> Installing dependencies..."
    @echo "   Development dependencies (dev & docs) will be installed by install-dev.{{NC}}"
    @uv sync --all-groups {{flags}}
    @echo "{{GREEN}}Dependencies installed.{{NC}}"
    @just _pre-commit-install-auto
    @echo "{{GREEN}}install-dev complete{{NC}}" >&2

# Install prod dependencies only
[group('setup')]
install-prod flags=UV_SYNC_FLAGS:
    @echo "{{CYAN}}=========> Installing dependencies (PROD)...{{NC}}" >&2
    @uv sync {{flags}}
    @echo "{{GREEN}}Dependencies installed.{{NC}}"
    @echo "{{GREEN}}install-prod complete{{NC}}" >&2

# ============================================================================
# Quality
# ============================================================================

# Install the git hooks (checks on commit, commit message format)
[group('quality')]
pre-commit-install:
    @echo "{{CYAN}}=========> Installing pre-commit...{{NC}}" >&2
    @uv run pre-commit install --hook-type pre-commit --hook-type commit-msg
    @echo "{{GREEN}}pre-commit-install complete{{NC}}" >&2

# Used by install-dev: install the Git hooks in a real checkout only (not in CI or Docker)
[private]
_pre-commit-install-auto:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -z "${CI:-}" ] && git rev-parse --git-dir >/dev/null 2>&1; then
        just pre-commit-install || echo "{{YELLOW}}Git hooks not installed (see the error above); fix it, then run: just pre-commit-install{{NC}}"
    fi

# Warn when the Git hooks are not installed (non-fatal; skipped in CI)
[group('quality')]
pre-commit-status:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -z "${CI:-}" ] && git rev-parse --git-dir >/dev/null 2>&1; then
        hooks=$(git rev-parse --git-path hooks)
        if [ -f "$hooks/pre-commit" ] && [ -f "$hooks/commit-msg" ]; then
            echo "{{GREEN}}Git hooks installed.{{NC}}"
        else
            echo "{{YELLOW}}WARNING: Git hooks are not installed, so commits and commit messages go unchecked. Run: just pre-commit-install{{NC}}"
        fi
    fi

# Run pre-commit checks; optional space-separated FILES limit them, extra args go to pre-commit
[group('quality')]
pre-commit files='' *args:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "{{CYAN}}=========> Running pre-commit...{{NC}}" >&2
    if [ -n "{{files}}" ]; then scope="--files {{files}}"; else scope="--all-files"; fi
    uv run pre-commit run $scope {{args}}
    echo "{{GREEN}}pre-commit complete{{NC}}" >&2

# Lint code with Ruff
[group('quality')]
lint:
    @echo "{{CYAN}}Linting code...{{NC}}" >&2
    @uv run ruff check .
    @echo "{{GREEN}}lint complete{{NC}}" >&2

# Format code with Ruff
[group('quality')]
format:
    @echo "{{CYAN}}Formatting code...{{NC}}" >&2
    @uv run ruff format .
    @echo "{{GREEN}}format complete{{NC}}" >&2

# Run static checks, comprehensive software validation and strict docs
[group('quality')]
check:
    @just pre-commit-status
    @just pre-commit
    @just test-all
    @just docs-build

# ============================================================================
# Run
# ============================================================================

# Run the addon server (http://127.0.0.1:7000 by default)
[group('run')]
run:
    @echo "{{CYAN}}Starting the addon server...{{NC}}" >&2
    @uv run stremio-addon

# ============================================================================
# Tests
# ============================================================================

# Run all self-contained software tests
[group('test')]
test-local: test-unit

# Run the unit tests and the built-wheel smoke (no integration tests exist yet)
[group('test')]
test-all *args:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -n "{{args}}" ]; then
        echo "test-all requires the full suite; use a focused target for extra args" >&2
        exit 1
    fi
    just test-local
    just test-installation

# Run package unit tests with pytest (n workers, default 4; empty selection fails)
[group('test')]
test-unit n='4' *args:
    @uv run pytest tests/unit --numprocesses={{n}} {{args}}

# Install the built wheel in a throwaway env and check the stremio-addon command loads
[group('test')]
test-installation: build-package
    #!/usr/bin/env bash
    set -euo pipefail
    wheel=$(ls -t dist/*.whl | head -1)
    uv run --isolated --no-project --with "$wheel" python -c \
        "from importlib.metadata import entry_points; ep = entry_points(group='console_scripts')['stremio-addon']; ep.load(); print('OK', ep.name, '->', ep.value)"

# ============================================================================
# Clean
# ============================================================================

# Removes all unused cache entries
[group('clean')]
prune-uv:
    @echo "{{CYAN}}=========> Prune uv cache...{{NC}}" >&2
    @uv cache prune
    @echo "{{GREEN}}prune-uv complete{{NC}}" >&2

# Removes all cache entries from the cache directory
[group('clean')]
clean-uv-cache:
    @echo "{{CYAN}}=========> Cleaning uv cache...{{NC}}" >&2
    @uv cache clean
    @echo "{{GREEN}}clean-uv-cache complete{{NC}}" >&2

# Clean up cache and temp files
[group('clean')]
clean: clean-uv-cache
    @echo "{{CYAN}}Cleaning up...{{NC}}" >&2
    @rm -rf .pytest_cache
    @rm -rf .ruff_cache
    @rm -rf __pycache__
    @find . -type d -name "__pycache__" -exec rm -rf {} +
    @echo "{{GREEN}}clean complete{{NC}}" >&2

# ============================================================================
# CI
# ============================================================================

# Install GitHub Actions act for local testing
[group('ci')]
install-act:
    @echo "{{CYAN}}=========> Installing github actions act to test locally{{NC}}" >&2
    @curl --proto '=https' --tlsv1.2 -sSf https://raw.githubusercontent.com/nektos/act/master/install.sh | bash
    @echo "{{YELLOW}}Github act version is :{{NC}}"
    @./bin/act --version
    @echo "{{GREEN}}install-act complete{{NC}}" >&2

# Run Github Actions locally
[group('ci')]
act: install-act
    @echo "{{CYAN}}Running Github Actions locally...{{NC}}" >&2
    @./bin/act --env-file .env
    @echo "{{GREEN}}act complete{{NC}}" >&2

# Clear GitHub local caches
[group('ci')]
clear_ci_cache:
    @echo "{{CYAN}}Clearing CI cache...{{NC}}" >&2
    @echo "{{YELLOW}}Clearing Github ACT local cache...{{NC}}"
    @rm -rf ~/.cache/act ~/.cache/actcache
    @echo "{{GREEN}}clear_ci_cache complete{{NC}}" >&2

# ============================================================================
# Build and docs
# ============================================================================

# Build and verify a wheel and sdist for every package
[group('build')]
build-package:
    #!/usr/bin/env bash
    set -euo pipefail
    echo "{{CYAN}}Building Python packages...{{NC}}" >&2
    rm -rf dist
    for project in {{PACKAGE_PROJECTS}}; do uv build --out-dir dist "$project" || exit 1; done
    uv run --no-sync python scripts/release_artifacts.py files {{PACKAGE_PROJECTS}}
    echo "{{GREEN}}build-package complete{{NC}}" >&2

# Serve documentation locally (requires install-dev or install-tools)
[group('docs')]
deploy-doc-local:
    @echo "{{CYAN}}Deploying documentation locally...{{NC}}" >&2
    @uv run --no-sync properdocs serve
    @echo "{{GREEN}}deploy-doc-local complete{{NC}}" >&2

# Build and deploy documentation to GitHub Pages (gh-pages branch; enable GitHub Pages for it in the repo settings)
[group('docs')]
deploy-doc-gh:
    @echo "{{CYAN}}Deploying documentation in github actions..{{NC}}" >&2
    @uv run --no-sync properdocs gh-deploy --strict
    @echo "{{GREEN}}deploy-doc-gh complete{{NC}}" >&2

# Build strict documentation without starting a server
[group('docs')]
docs-build:
    @uv run --no-sync properdocs build -f properdocs.yml --strict --site-dir "$(mktemp -d)"

# ============================================================================
# Docker
# ============================================================================

# Build the production Docker image
[group('docker')]
docker-build:
    @echo "{{CYAN}}Building docker image...{{NC}}" >&2
    @docker build -t {{CONTAINER_NAME}} --progress=plain .
    @echo "{{GREEN}}docker-build complete{{NC}}" >&2

# Run the addon in Docker on PORT (default 7000)
[group('docker')]
docker-prod: docker-build
    @echo "{{CYAN}}Running the addon on port {{PORT}}...{{NC}}" >&2
    @docker run -it --rm --name {{CONTAINER_NAME}} -p {{PORT}}:7000 {{CONTAINER_NAME}}

# ============================================================================
# Release
# Local releases and .github/workflows/release.yml use the same guarded recipes.
# semantic-release builds and validates packages before publishing a version.
# ============================================================================

# Report whether a release can run: branch, tree, origin sync, tag, GitHub release
[group('release')]
release-status:
    @uv run --no-sync python scripts/release_status.py

# Build, version, CHANGELOG, commit, tag, push and GitHub release (main/dev, clean, in sync)
[group('release')]
release-version:
    #!/usr/bin/env bash
    set -euo pipefail
    branch=$(git rev-parse --abbrev-ref HEAD)
    case "$branch" in main|dev) ;; *) echo "Release from main or dev only (on $branch)" >&2; exit 1 ;; esac
    if [ -n "$(git status --porcelain)" ]; then printf 'Uncommitted changes: commit or stash them first (a release commit would carry them):\n%s\n' "$(git status --porcelain)" >&2; exit 1; fi
    git fetch -q origin "$branch" || exit 1
    head=$(git rev-parse HEAD) || exit 1
    if [ "$head" != "$(git rev-parse "origin/$branch")" ]; then echo "$branch is not in sync with origin/$branch (ahead/behind: $(git rev-list --left-right --count "$branch...origin/$branch")): pull or push first" >&2; exit 1; fi
    tag=$(uv run --no-sync python scripts/release_artifacts.py tag) || exit 1
    tagged=false
    [ "$head" != "$(git rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null || true)" ] || tagged=true
    if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$head" != "${GITHUB_SHA:-}" ]; then
        if [ "$tagged" != true ] || [ "$(git rev-parse HEAD^ 2>/dev/null || true)" != "${GITHUB_SHA:-}" ] || \
           [ "$(git log -1 --format=%s)" != "chore(release): $tag [skip ci]" ] || \
           git rev-parse -q --verify HEAD^2 >/dev/null 2>&1; then
            echo "Branch advanced beyond the tested commit; release from its own validated workflow" >&2; exit 1
        fi
        changes=$(git diff --name-only "$GITHUB_SHA" HEAD) || exit 1
        for path in $changes; do
            case "$path" in CHANGELOG.md|uv.lock|pyproject.toml|backend/pyproject.toml|frontend/pyproject.toml) ;;
            *) echo "Release retry contains unvalidated application changes" >&2; exit 1 ;; esac
        done
    fi
    GH_TOKEN="${GH_TOKEN:-}"
    if [ -z "$GH_TOKEN" ]; then GH_TOKEN=$(gh auth token 2>/dev/null) || GH_TOKEN=""; fi
    if [ -z "$GH_TOKEN" ]; then
        if [ -t 0 ]; then
            echo "Not logged in: run 'gh auth login', or paste a token now."
            printf "GitHub token (repo scope, input hidden): "; stty -echo; read -r GH_TOKEN; stty echo; echo
        else echo "No GitHub token: set GH_TOKEN or run gh auth login" >&2; exit 1; fi
    fi
    export GH_TOKEN
    output() { [ -z "${GITHUB_OUTPUT:-}" ] || printf 'released=%s\ntagged=%s\nversion=%s\ntag=%s\n' "$1" "$2" "${3#v}" "$3" >> "$GITHUB_OUTPUT"; }
    if [ "$tagged" = true ]; then echo "$tag already exists at HEAD; artifact upload can be retried"; output false true "$tag"; exit 0; fi
    [ -n "${GIT_COMMIT_AUTHOR:-}" ] || GIT_COMMIT_AUTHOR="$(git config user.name) <$(git config user.email)>"
    export GIT_COMMIT_AUTHOR
    version=$(PYTHONPATH=. uv run --group dev semantic-release version --print) || exit 1
    if [ -z "$version" ] || git rev-parse -q --verify "refs/tags/v$version" >/dev/null; then
        echo "No releasable commit since the last tag"; output false false "$tag"; exit 0
    fi
    PYTHONPATH=. GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null \
        uv run --group dev semantic-release -v version || exit 1
    echo "Released v$version"; output true true "v$version"

# Attach every package's wheel and sdist to the current GitHub release
[group('release')]
release-assets:
    #!/usr/bin/env bash
    set -euo pipefail
    tag=$(uv run --no-sync python scripts/release_artifacts.py tag) || exit 1
    files=$(uv run --no-sync python scripts/release_artifacts.py files {{PACKAGE_PROJECTS}}) || exit 1
    if [ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" != "$(git rev-parse HEAD)" ]; then
        echo "$tag must point at HEAD before uploading its artifacts" >&2; exit 1
    fi
    if ! gh release view "$tag" >/dev/null 2>&1; then
        case "$tag" in *-*) pre="--prerelease" ;; *) pre="" ;; esac
        gh release create "$tag" --verify-tag --title "$tag" --generate-notes $pre || exit 1
    fi
    gh release upload "$tag" $files --clobber

# Build and publish a new release, or finish uploading the release at HEAD
[group('release')]
release:
    #!/usr/bin/env bash
    set -euo pipefail
    just release-version
    tag=$(uv run --no-sync python scripts/release_artifacts.py tag) || exit 1
    if [ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null || true)" != "$(git rev-parse HEAD)" ]; then
        echo "Nothing released: stopping"; exit 0
    fi
    uv run --no-sync python scripts/release_artifacts.py files {{PACKAGE_PROJECTS}} >/dev/null 2>&1 || \
        just build-package || exit 1
    just release-assets
