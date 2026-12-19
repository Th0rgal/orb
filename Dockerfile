# =============================================================================
# sandboxed.sh — All-in-One Docker Image
# =============================================================================
# Multi-stage build: Pure Lean 4 Core backend + runtime with AI CLIs
# Formerly known as "Open Agent"
#
# Build:   docker build -t sandboxed-sh .
# Run:     docker compose up
# =============================================================================

# ---------------------------------------------------------------------------
# Stage 1: Lean 4 builder (zero Rust / Cargo)
# ---------------------------------------------------------------------------
ARG LEAN_BUILDER=lean-source-builder
FROM ubuntu:24.04 AS lean-source-builder
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential pkg-config git libssl-dev libsqlite3-dev bubblewrap zstd ca-certificates curl python3 \
    && rm -rf /var/lib/apt/lists/* \
    && BUILD_ARCH="$(dpkg --print-architecture)" \
    && case "$BUILD_ARCH" in \
         amd64) \
           LEAN_PLATFORM=linux; \
           LEAN_SHA256=dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1; \
           RUSTUP_TARGET=x86_64-unknown-linux-gnu; \
           RUSTUP_SHA256=20a06e644b0d9bd2fbdbfd52d42540bdde820ea7df86e92e533c073da0cdd43c ;; \
         arm64) \
           LEAN_PLATFORM=linux_aarch64; \
           LEAN_SHA256=58a922df91f3ffb084639f0cacc2cf370716c520a41d26c2a4da7e22fc31078f; \
           RUSTUP_TARGET=aarch64-unknown-linux-gnu; \
           RUSTUP_SHA256=e3853c5a252fca15252d07cb23a1bdd9377a8c6f3efa01531109281ae47f841c ;; \
         *) echo "Unsupported Docker build architecture: $BUILD_ARCH" >&2; exit 1 ;; \
       esac \
    && LEAN_ARCHIVE="/tmp/lean-4.37.1-${LEAN_PLATFORM}.tar.zst" \
    && curl --retry 5 --retry-all-errors -fsSL \
       "https://github.com/leanprover/lean4/releases/download/v4.37.1/lean-4.37.1-${LEAN_PLATFORM}.tar.zst" \
       -o "$LEAN_ARCHIVE" \
    && echo "${LEAN_SHA256}  ${LEAN_ARCHIVE}" | sha256sum -c - \
    && mkdir -p /opt/lean-4.37.1 \
    && tar --zstd -xf "$LEAN_ARCHIVE" --strip-components=1 -C /opt/lean-4.37.1 \
    && rm -f "$LEAN_ARCHIVE" \
    && RUSTUP_ARCHIVE="/tmp/rustup-init" \
    && curl --retry 5 --retry-all-errors -fsSL \
       "https://static.rust-lang.org/rustup/archive/1.28.2/${RUSTUP_TARGET}/rustup-init" \
       -o "$RUSTUP_ARCHIVE" \
    && echo "${RUSTUP_SHA256}  ${RUSTUP_ARCHIVE}" | sha256sum -c - \
    && chmod 0755 "$RUSTUP_ARCHIVE" \
    && RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo "$RUSTUP_ARCHIVE" -y --no-modify-path --profile minimal --default-toolchain 1.93.0 \
    && rm -f "$RUSTUP_ARCHIVE"
ENV RUSTUP_HOME="/opt/rustup" CARGO_HOME="/opt/cargo" PATH="/opt/lean-4.37.1/bin:/opt/cargo/bin:${PATH}"

WORKDIR /build

COPY lean/lean-toolchain lean/turbo-lean-revision lean/
RUN set -euo pipefail \
    && revision="$(tr -d '[:space:]' < lean/turbo-lean-revision)" \
    && [[ "$revision" =~ ^[0-9a-f]{40}$ ]] \
    && source_dir="/tmp/turbo-lean-${revision}" \
    && rm -rf "$source_dir" \
    && git init -q "$source_dir" \
    && git -C "$source_dir" fetch --depth 1 https://github.com/lfglabs-dev/turbo-lean.git "$revision" \
    && git -C "$source_dir" checkout -q FETCH_HEAD \
    && test "$(git -C "$source_dir" rev-parse HEAD)" = "$revision" \
    && test -z "$(git -C "$source_dir" status --porcelain)" \
    && test "$(cat "$source_dir/lean/lean-toolchain")" = "$(cat lean/lean-toolchain)" \
    && CARGO_BUILD_JOBS=2 CARGO_TARGET_DIR="$source_dir/target" cargo build --release --locked --manifest-path "$source_dir/Cargo.toml" -p turbo-lean \
    && git -C "$source_dir" diff --exit-code \
    && install -m 0755 "$source_dir/target/release/turbo-lean" "$CARGO_HOME/bin/turbo-lean" \
    && rm -rf "$source_dir" \
    && turbo-lean --version

COPY lean/ lean/
COPY shared/ shared/
COPY catalog/ catalog/
COPY scripts/ scripts/
# Lean embeds these files at compile time.
COPY lean/OrbCore/pi/orb-extension/index.ts pi/orb-extension/
COPY orb/src/modelSuccessors.json orb/src/projectHistoryRules.json orb/src/voiceLanguages.json orb/src/

ARG LEAN_BINARIES="orb-core desktop-mcp workspace-mcp automation-manager-mcp sandboxed-mcp"
RUN mkdir -p /out \
    && ./scripts/build_orb_bins.sh --out-dir /out $(printf -- '--only %s ' $LEAN_BINARIES)

# CI builds on Ubuntu 24.04 (the runtime ABI) with cached turbo-lean. Local
# docker builds keep the source builder; --build-arg LEAN_BUILDER=lean-prebuilt
# selects the prebuilt stage in CI without executing the source builder.
FROM ubuntu:24.04 AS lean-prebuilt
COPY docker/prebuilt/ /out/
RUN test -x /out/orb-core && test -x /out/desktop-mcp \
    && test -x /out/workspace-mcp && test -x /out/automation-manager-mcp \
    && test -x /out/sandboxed-mcp && ln -sfn orb-core /out/sandboxed-sh

FROM ${LEAN_BUILDER} AS lean-builder

# ---------------------------------------------------------------------------
# Stage 2: Runtime (Ubuntu 24.04 for native debootstrap support)
# ---------------------------------------------------------------------------
FROM ubuntu:24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive

# -- Core system deps --------------------------------------------------------
# Ubuntu 24.04 publishes wlrctl only for amd64.
RUN set -- \
    && if [ "$(dpkg --print-architecture)" = amd64 ]; then set -- wlrctl; fi \
    && apt-get update && apt-get install -y --no-install-recommends \
    git curl jq sqlite3 libsqlite3-0 libssl3t64 zstd unzip openssh-client ca-certificates gnupg python3 python3-yaml caddy \
    # nspawn / container workspaces
    systemd-container debootstrap util-linux \
    # Wayland app streaming and automation
    sway grim wtype "$@" wf-recorder wayvnc cage imagemagick \
    tesseract-ocr at-spi2-core \
    fonts-liberation fonts-dejavu fonts-noto \
    # Chromium
    chromium-browser \
    && rm -rf /var/lib/apt/lists/* \
    # Add plucky (25.04) script for future Ubuntu releases
    && ln -sf gutsy /usr/share/debootstrap/scripts/plucky

# Core starts a userspace WireGuard tunnel for each admitted AirVPN session.
COPY scripts/install_wireproxy.sh /tmp/install_wireproxy.sh
RUN /tmp/install_wireproxy.sh /usr/local/bin && rm /tmp/install_wireproxy.sh

# -- Node.js 20 (for Claude Code CLI & MCP servers) ----------------------------
RUN curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# -- Bun (preferred package manager for global installs + bunx) ---------------
RUN curl -fsSL https://bun.sh/install | bash \
    && install -m 0755 /root/.bun/bin/bun /usr/local/bin/bun \
    && install -m 0755 /root/.bun/bin/bunx /usr/local/bin/bunx

# Caddy uses Ubuntu's signed security/update archives. The separate Cloudsmith
# index is signed by an expired key; signature verification must stay enabled.

# -- Pre-install AI harness CLIs (optional — agents still work if these fail) -
# Uses bun for global installs (faster than npm, and our preferred package manager)
ENV PATH="/root/.bun/bin:/root/.cache/.bun/bin:${PATH}"
RUN bun install -g @anthropic-ai/claude-code@latest \
    && echo "[docker] Claude Code CLI installed: $(claude --version 2>/dev/null || echo 'unknown')" \
    || echo "[docker] WARNING: Claude Code CLI install failed (will be installed on first mission)"
RUN curl -fsSL https://opencode.ai/install | bash -s -- --no-modify-path \
    && install -m 0755 /root/.opencode/bin/opencode /usr/local/bin/opencode \
    && echo "[docker] OpenCode CLI installed: $(opencode --version 2>/dev/null || echo 'unknown')" \
    || echo "[docker] WARNING: OpenCode CLI install failed (will be installed on first mission)"
RUN curl -fsSL https://x.ai/cli/install.sh | GROK_BIN_DIR=/usr/local/bin bash \
    && echo "[docker] Grok Build CLI installed: $(grok --version 2>/dev/null || echo 'unknown')" \
    || echo "[docker] WARNING: Grok Build CLI install failed (will be installed on first mission)"

# Pin Google's Linux release assets independently for each architecture.
RUN set -eu; \
    AGY_VERSION=1.5.29; \
    BUILD_ARCH="$(dpkg --print-architecture)"; \
    case "$BUILD_ARCH" in \
      amd64) AGY_PLATFORM=x64; AGY_SHA256=617ab53be8c77ad6c496ca9d3d108f569612b82785d639c69c45b0075b263555 ;; \
      arm64) AGY_PLATFORM=arm64; AGY_SHA256=b9669b72775e0fe604ae71389b2b4fd34bf4a0dc8ed4edae7806349a677a6a20 ;; \
      *) echo "Unsupported Antigravity CLI architecture: $BUILD_ARCH" >&2; exit 1 ;; \
    esac; \
    agy_tmp="$(mktemp -d)"; \
    trap 'rm -rf "$agy_tmp"' EXIT; \
    archive="$agy_tmp/agy.tar.gz"; \
    curl --retry 5 --retry-all-errors -fsSL \
      "https://github.com/google-antigravity/antigravity-cli/releases/download/${AGY_VERSION}/agy_cli_linux_${AGY_PLATFORM}.tar.gz" \
      -o "$archive"; \
    printf '%s  %s\n' "$AGY_SHA256" "$archive" | sha256sum -c -; \
    tar -xzf "$archive" -C "$agy_tmp" antigravity; \
    install -m 0755 "$agy_tmp/antigravity" /usr/local/bin/agy; \
    mkdir "$agy_tmp/home"; \
    agy_version="$(HOME="$agy_tmp/home" /usr/local/bin/agy --version)"; \
    if [ "$agy_version" != "$AGY_VERSION" ]; then \
      printf '[docker] Expected Antigravity CLI %s, got %s\n' "$AGY_VERSION" "$agy_version" >&2; \
      exit 1; \
    fi; \
    printf '[docker] Antigravity CLI installed: %s\n' "$agy_version"
# Isolate Python dependencies from the system interpreter. This version is
# exercised by the native ACP session/tool/resume contract tests.
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv \
    && rm -rf /var/lib/apt/lists/* \
    && python3 -m venv /opt/mistral-vibe \
    && /opt/mistral-vibe/bin/pip install --no-cache-dir mistral-vibe==2.19.1 \
    && ln -s /opt/mistral-vibe/bin/vibe /usr/local/bin/vibe \
    && ln -s /opt/mistral-vibe/bin/vibe-acp /usr/local/bin/vibe-acp

# -- Copy native Lean 4 binaries from builder --------------------------------
COPY --from=lean-builder /out/ /usr/local/bin/
COPY --chmod=0644 scripts/orb-node-provision.sh /usr/local/lib/orb/orb-node-provision.sh

# -- Caddy config + entrypoint -----------------------------------------------
COPY docker/Caddyfile /etc/caddy/Caddyfile
RUN caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
COPY docker/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# -- Working directories ------------------------------------------------------
RUN mkdir -p /root/.sandboxed-sh /root/.claude /root/.gemini/antigravity-cli /root/work/screenshots

# -- Environment defaults -----------------------------------------------------
ENV HOST=127.0.0.1 \
    PORT=3000 \
    WORKING_DIR=/root \
    DEV_MODE=false \
    DESKTOP_ENABLED=true \
    DESKTOP_RESOLUTION=1920x1080 \
    GIT_TERMINAL_PROMPT=0

EXPOSE 80
VOLUME ["/root/.sandboxed-sh", "/root/.claude", "/root/.gemini/antigravity-cli"]

ENTRYPOINT ["/entrypoint.sh"]
