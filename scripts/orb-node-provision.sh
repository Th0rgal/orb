#!/usr/bin/env bash
# Core delivers this script and enroll.env through the provider file API. Run as
# root inside a disposable guest, never on Core. Only the two explicit static
# Codex modes below are intended for physical workers (x86_64 or aarch64). They exit
# before enrollment. Heavy tools belong in the image.
# Credentials are read by systemd from a private file, never passed in argv/logs.
set -euo pipefail
cd /
umask 077
[[ $(id -u) == 0 ]] || { printf '%s\n' 'provisioning requires root' >&2; exit 1; }
host_arch=$(uname -m)
[[ $host_arch == x86_64 || $host_arch == aarch64 ]] || { printf '%s\n' 'unsupported provisioning architecture' >&2; exit 1; }

node_user=orbnode
as_node() {
  if command -v setpriv >/dev/null; then setpriv --reuid="$node_user" --regid="$node_user" --init-groups "$@"
  else runuser -u "$node_user" -g "$node_user" -- "$@"; fi
}

CODEX_VERSION=0.177.3
CODEX_URL=https://registry.npmjs.org/@openai/codex/-/codex-$CODEX_VERSION-linux-x64.tgz
CODEX_SHA256=1f073be2c74e5e2377e7e0590ba428b1638f38e22939bc1796f8d9040187c008
CODEX_EXE_SHA256=09896056e5ecc23fa753f5bc300cdde6bf0226f5d09aa2fe9f3e7271bfc72d5e
CODEX_HOST_SHA256=3ce2ec422fe8b673d2ca02e5248c317429c8366bd85fa7f279c89a6d4612412a
CODEX_VENDOR_TRIPLE=x86_64-unknown-linux-musl
if [[ $host_arch == aarch64 ]]; then
  CODEX_URL=https://registry.npmjs.org/@openai/codex/-/codex-$CODEX_VERSION-linux-arm64.tgz
  CODEX_SHA256=b0e25a0111b6302ede307ce9736daa7623c88cfe174dab345d0a94f6840a91dd
  CODEX_EXE_SHA256=84ca8a7c07da3efff57c517d4e7936b73c6297d6be744c2281acebcd48de82f8
  CODEX_HOST_SHA256=0142e06abfe1f2d4003d8821794dadba9b02011253ba891b9e9760580e3760b5
  CODEX_VENDOR_TRIPLE=aarch64-unknown-linux-musl
fi
verify_sha256() {
  local got
  got=$(sha256sum "$1" | cut -d' ' -f1)
  [[ $got == "$2" ]] || { printf 'sha256 mismatch for %s: expected %s, got %s\n' "$1" "$2" "$got" >&2; exit 1; }
}

fetch_pinned() {
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --retry 3 --max-time 60 "$1" -o "$3"
  verify_sha256 "$3" "$2"
}

# Image builds, guest enrollment and static workers use this same install.
# Stage the new digest first. A private node generation and its predecessor
# can then resolve different tested bytes without changing the public default.
stage_public_codex() (
  set -euo pipefail
  umask 022
  local base=/opt/orb/codex bin=/opt/orb/bin target=/opt/orb/bin/codex
  local profile=${2:-guest} probe="$bin/sandboxed-node"
  local pair=$CODEX_EXE_SHA256-$CODEX_HOST_SHA256
  local generation=$base/$pair
  # Publishing the managed root disables PATH fallback. On first install
  # publish it atomically with the approved pair, never before the probe.
  # Early staging and activation run before enrollment creates these parents.
  if [[ $profile == static ]]; then
    # Physical worker service identity is fixed by deploy/systemd/orb-node.service.
    node_user=sandboxed-node
    probe=/usr/local/bin/sandboxed-node
    [[ $(id -u "$node_user") =~ ^[1-9][0-9]*$ && -x $probe && -f $probe ]] || {
      echo 'missing static node executable or unprivileged service account' >&2
      exit 1
    }
    # Validate ancestors before creating anything or opening the lock.
    check_static_paths /opt /opt/orb "$bin" "$base.install.lock"
    [[ ! -e $base.install.lock || -f $base.install.lock ]] || exit 1
  fi
  mkdir -p "$bin"
  exec 9>>"$base.install.lock"
  flock -x 9
  if [[ $profile == static ]]; then
    # A previous installer may have changed the generation while we waited.
    check_static_paths "$probe" "$base" "$generation" "$generation/bin" \
      "$generation/bin/codex" "$generation/bin/codex-code-mode-host" \
      "$generation/.orb-probe" "$target" "$target.prev"
    [[ ! -e $target || -f $target ]] || exit 1
  fi
  [[ ! -L $base && ( ! -e $base || -d $base ) ]] || exit 1
  local tmp
  tmp=$(mktemp -d "$base.stage.XXXXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  local candidate=$generation host=bin/codex-code-mode-host
  if [[ -e $generation || -L $generation ]]; then
    [[ -d $generation && ! -L $generation && ! -L $generation/bin &&
       -f $generation/bin/codex && ! -L $generation/bin/codex && -x $generation/bin/codex ]] || exit 1
    verify_sha256 "$generation/bin/codex" "$CODEX_EXE_SHA256"
  fi
  if [[ ! -f $generation/$host || -L $generation/$host || ! -x $generation/$host ||
        $(sha256sum "$generation/$host" | cut -d' ' -f1) != "$CODEX_HOST_SHA256" ]]; then
    fetch_pinned "$CODEX_URL" "$CODEX_SHA256" "$tmp/archive.tgz"
    tar -xzf "$tmp/archive.tgz" -C "$tmp" --strip-components=1 --no-same-owner
    candidate=$tmp/vendor/${CODEX_VENDOR_TRIPLE:-x86_64-unknown-linux-musl}
    chmod -R a+rX,go-w "$candidate"
    chmod 0711 "$tmp" "$tmp/vendor"
  fi
  [[ ! -L $candidate && ! -L $candidate/bin ]] || exit 1
  for file in "$candidate/bin/codex" "$candidate/$host"; do
    [[ -f $file && -x $file && ! -L $file ]] || exit 1
  done
  verify_sha256 "$candidate/bin/codex" "$CODEX_EXE_SHA256"
  verify_sha256 "$candidate/$host" "$CODEX_HOST_SHA256"
  local receipt
  receipt=$(as_node env -i PATH=/usr/bin:/bin timeout 30 "$probe" --version --codex-probe "$candidate")
  [[ $receipt == "orb-codex-probe-v2 $pair" ]] || {
    echo 'Codex runtime probe failed or node too old, retaining public launcher' >&2
    exit 1
  }
  verify_sha256 "$candidate/bin/codex" "$CODEX_EXE_SHA256"
  verify_sha256 "$candidate/$host" "$CODEX_HOST_SHA256"
  printf '%s\n' "$receipt" >"$tmp/approved"
  if [[ ! -e $generation ]]; then
    mv -Tf "$tmp/approved" "$candidate/.orb-probe"
    if [[ ! -e $base ]]; then
      mkdir -m 0755 "$tmp/ready"
      mv -T "$candidate" "$tmp/ready/$pair"
      mv -T "$tmp/ready" "$base"
    else
      mv -T "$candidate" "$generation"
    fi
  elif [[ $candidate != "$generation" ]]; then
    # Repair just the lost helper with the freshly probed identical bytes.
    verify_sha256 "$generation/bin/codex" "$CODEX_EXE_SHA256"
    mv -Tf "$candidate/$host" "$generation/$host"
  fi
  if [[ -f $tmp/approved ]]; then mv -Tf "$tmp/approved" "$generation/.orb-probe"; fi
  if [[ $1 == stage ]]; then exit 0; fi
  cat >"$tmp/launcher" <<LAUNCH
#!/bin/sh
V=$generation
PATH="\$V/codex-path:\$PATH" CODEX_MANAGED_BY_NPM=1 exec "\$V/bin/codex" "\$@"
LAUNCH
  chmod 0755 "$tmp/launcher"
  if [[ -f $target ]]; then
    if cmp -s "$tmp/launcher" "$target" && [[ -x $target ]]; then exit 0; fi
    cp -Pp "$target" "$tmp/previous"
    mv -Tf "$tmp/previous" "$target.prev"
  fi
  mv -Tf "$tmp/launcher" "$target"
)

check_static_paths() {
  local path mode
  for path in "$@"; do
    [[ ! -L $path ]] || { echo "unexpected symlink: $path" >&2; exit 1; }
    [[ -e $path ]] || continue
    mode=$(stat -c %a "$path")
    if [[ ! -O $path ]] || (( 8#$mode & 022 )); then
      echo "unsafe owner or permissions: $path" >&2
      exit 1
    fi
  done
}

case "$#:${1:-}" in
  1:--stage-static-codex) stage_public_codex stage static; exit 0 ;;
  1:--activate-static-codex) stage_public_codex activate static; exit 0 ;;
  1:--stage-codex) stage_public_codex stage; exit 0 ;;
  1:--activate-codex) stage_public_codex activate; exit 0 ;;
  2:https://*) ;;
  *) echo 'expected an explicit Codex mode or guest URL and machine ID' >&2; exit 1 ;;
esac

[[ -r /home/user/.orb/enroll.env ]] || { printf '%s\n' 'missing enrollment file' >&2; exit 1; }

# The provider base image is intentionally not trusted to contain a current node.
# Core must set these two non-secret arguments; shell metacharacters remain data.
core_url=${1:?Core public HTTPS URL required}
machine_id=${2:?managed machine id required}
[[ $core_url == https://* && $core_url != *$'\n'* && $core_url != *$'\r'* ]] || exit 1
[[ $machine_id =~ ^[A-Za-z0-9_-]+$ ]] || exit 1

systemctl stop orb-node.service 2>/dev/null || true
getent group orbnode >/dev/null || groupadd --system orbnode
id orbnode >/dev/null 2>&1 || useradd --system --gid orbnode --create-home --home-dir /var/lib/orb-node --shell /bin/bash orbnode
install -d -m 0750 -o orbnode -g orbnode /var/lib/orb-node /var/lib/orb-node/work
# The node runs as orbnode. A root-only /etc/resolv.conf (lean.ci image, 15 Nov) leaves it without DNS:
# every enrolment attempt then fails at once while root curl still works.
if [ -e /etc/resolv.conf ]; then chmod a+r /etc/resolv.conf || true; fi
# Name every directory on the node's path: this script runs with umask 077, and
# some coreutils builds create missing parents with the umask instead of 0755,
# which leaves /opt/orb closed to orbnode (systemd then fails with 203/EXEC).
install -d -m 0755 /opt/orb /opt/orb/bin
chmod 0755 /opt/orb /opt/orb/bin
install -d -m 0700 /etc/orb
install -m 0600 -o root -g root /home/user/.orb/enroll.env /etc/orb/enroll.env

# Forks and restored snapshots must not reuse the parent's cached node identity.
rm -f /var/lib/orb-node/node.cred
rm -rf /var/lib/orb-node/work/managed-auth /var/lib/orb-node/.paloma-secrets \
  /var/lib/orb-node/work/caches/home/.paloma-secrets /run/user/*/paloma-secrets
find /var/lib/orb-node /home -maxdepth 6 \
  \( -path '/var/lib/orb-node/work/caches/elan' \
     -o -path '/var/lib/orb-node/work/caches/rustup' \
     -o -path '/var/lib/orb-node/work/caches/cargo' \
     -o -path '/var/lib/orb-node/work/caches/lake' \
     -o -path '/var/lib/orb-node/work/caches/xdg' \
     -o -name .git -o -name .lake -o -name target -o -name node_modules \) -prune \
  -o -name .paloma-secrets -prune -exec rm -rf -- {} +
node_tmp=$(mktemp /opt/orb/bin/.sandboxed-node.XXXXXX)
trap 'rm -f "$node_tmp"' EXIT
curl --fail --silent --show-error --proto '=https' --tlsv1.2 --max-time 60 \
  "${core_url%/}/api/managed-machines/bootstrap-binary/$machine_id" -o "$node_tmp"
# Refuse HTML/error pages and wrong-arch binaries before replacing the live node:
# ELF magic, 64-bit, little-endian, and e_machine matching host arch at offset 18
# (62 / 3e00 for x86_64, 183 / b700 for aarch64).
# coreutils only, so a minimal guest image without Python can still enrol.
elf_header=$(od -An -tx1 -N20 "$node_tmp" | tr -d ' \n')
expected_machine=3e00
[[ $host_arch == aarch64 ]] && expected_machine=b700
[[ ${#elf_header} == 40 && ${elf_header:0:12} == 7f454c460201 && ${elf_header:36:4} == "$expected_machine" ]] ||
  { printf 'bootstrap node is not Linux %s ELF\n' "$host_arch" >&2; exit 1; }
chmod 0755 "$node_tmp"
node_bytes=$(wc -c < "$node_tmp")
node_sha256=$(sha256sum "$node_tmp" | cut -d' ' -f1)
printf '%s\n' "[orb-node-provision] node path=/opt/orb/bin/sandboxed-node bytes=$node_bytes sha256=$node_sha256"
# Catch a loader failure or SIGILL as the service user before replacing
# a working installation. Keep the minimal guest path free of Python.
if ! command -v setpriv >/dev/null && ! command -v runuser >/dev/null; then
  echo 'cannot probe bootstrap node as orbnode: setpriv or runuser is required' >&2
  exit 1
fi
as_node env -i PATH=/usr/bin:/bin timeout -k 2s 10s "$node_tmp" --version >/dev/null || {
  status=$?
  printf 'bootstrap node startup failed as orbnode (exit %s)\n' "$status" >&2
  { namei -l "$node_tmp"; findmnt -T /opt/orb/bin -no TARGET,OPTIONS; } >&2 2>&1 || true
  exit "$status"
}
mv -f "$node_tmp" /opt/orb/bin/sandboxed-node
trap - EXIT

install -d -m 1777 -o orbnode -g orbnode /tmp/opencode
mkdir -p /etc/tmpfiles.d
printf '%s\n' 'd /tmp/opencode 1777 orbnode orbnode -' > /etc/tmpfiles.d/orb-opencode.conf

# Bare provider guests (lean.ci Ubuntu 26.04 rootfs, Colab runtimes) do not use
# Boat's pre-baked orb-node-base image: install pinned CLI harnesses and expose
# /opt/elan at /opt/orb/elan when absent so remote opencode/claude/codex turns
# and Lean builds succeed without exit 127. On Boat's orb-node-base image these
# paths already exist and this block is a fast no-op.
TOOLS_DIR=/opt/sandboxed-tools
OPENCODE_VERSION=1.19.3
CLAUDE_VERSION=2.1.322
PI_VERSION=1.9.0
# OpenCode 2.x beside the default 1.x, only for Google AI Ultra plan turns (docs/harnesses/google-ai-plan.md).
OPENCODE_V2_VERSION=2.5.1
if [[ $host_arch == aarch64 ]]; then
  OPENCODE_URL=https://github.com/anomalyco/opencode/releases/download/v$OPENCODE_VERSION/opencode-linux-arm64.tar.gz
  OPENCODE_SHA256=7900818a6a98881edbbadab4b7525940eff3b9750040c200481f9f56cacee405
  CLAUDE_URL=https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64/-/claude-code-linux-arm64-$CLAUDE_VERSION.tgz
  CLAUDE_SHA256=74da2ac1f318733a976390a48486756ed8fd99dcc4bdb0b484e3cfd63f61ae5c
  PI_URL=https://github.com/earendil-works/pi/releases/download/v$PI_VERSION/pi-linux-arm64.tar.gz
  PI_SHA256=e3608e828dacdfaf0e02f5fece102ce71a11659027f2c8c902818684de1e27ad
  OPENCODE_V2_URL=https://github.com/anomalyco/opencode/releases/download/v$OPENCODE_V2_VERSION/opencode-linux-arm64.tar.gz
  OPENCODE_V2_SHA256=6afc1b953127381518082622e338aec53d4f11f4840d99c3123e3b8845f23372
else
  OPENCODE_URL=https://github.com/anomalyco/opencode/releases/download/v$OPENCODE_VERSION/opencode-linux-x64-baseline.tar.gz
  OPENCODE_SHA256=531cff2441129c30f0edd5878af494108ad07f5feb46d7ee29a2a5b830a5765d
  CLAUDE_URL=https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64/-/claude-code-linux-x64-$CLAUDE_VERSION.tgz
  CLAUDE_SHA256=3cc175d82980c20ab66057d345bd2d913244f8cf1791d10722a1225214b57219
  PI_URL=https://github.com/earendil-works/pi/releases/download/v$PI_VERSION/pi-linux-x64.tar.gz
  PI_SHA256=fd0226bf0c1d11de33d7915d61fabc06f06c0549e9a5f2d4d936636a0293e842
  OPENCODE_V2_URL=https://github.com/anomalyco/opencode/releases/download/v$OPENCODE_V2_VERSION/opencode-linux-x64-baseline.tar.gz
  OPENCODE_V2_SHA256=44fb9fb3de611c98ea42a1f5b5fc016952044f69afafd392b86f867b64291def
fi

# Minimal provider images can enroll for non-Codex work without Python.
# Never activate an unprobed binary or permit an implicit PATH fallback.
if [[ -x /usr/bin/python3 || -x /bin/python3 ]]; then
  stage_public_codex activate
else
  install -d -m 0755 /opt/orb/codex
  printf '%s\n' 'Codex unavailable until Python 3 is installed and --activate-codex succeeds' >&2
fi
if [[ ! -x /opt/orb/bin/opencode || ! -x /opt/orb/bin/opencode-v2 || ! -x /opt/orb/bin/claude || ! -x /opt/orb/bin/pi ]]; then
  dl_dir=$(mktemp -d /tmp/.orb-tools.XXXXXX)
  trap 'rm -rf "$dl_dir"' EXIT
  install -d -m 0755 "$TOOLS_DIR"
  if [[ ! -x /opt/orb/bin/opencode ]]; then
    oc_dir=$TOOLS_DIR/opencode/$OPENCODE_VERSION
    if [[ ! -x $oc_dir/opencode ]]; then
      fetch_pinned "$OPENCODE_URL" "$OPENCODE_SHA256" "$dl_dir/opencode.tgz"
      install -d -m 0755 "$oc_dir"
      tar -xzf "$dl_dir/opencode.tgz" -C "$oc_dir" --no-same-owner opencode
      chmod 0755 "$oc_dir/opencode"
    fi
    ln -sfn "$oc_dir/opencode" /opt/orb/bin/opencode
  fi
  if [[ ! -x /opt/orb/bin/opencode-v2 ]]; then
    oc2_dir=$TOOLS_DIR/opencode-v2/$OPENCODE_V2_VERSION
    if [[ ! -x $oc2_dir/opencode ]]; then
      fetch_pinned "$OPENCODE_V2_URL" "$OPENCODE_V2_SHA256" "$dl_dir/opencode-v2.tgz"
      install -d -m 0755 "$oc2_dir"
      tar -xzf "$dl_dir/opencode-v2.tgz" -C "$oc2_dir" --no-same-owner opencode
      chmod 0755 "$oc2_dir/opencode"
    fi
    ln -sfn "$oc2_dir/opencode" /opt/orb/bin/opencode-v2
  fi
  if [[ ! -x /opt/orb/bin/claude ]]; then
    cl_dir=$TOOLS_DIR/claude/$CLAUDE_VERSION
    if [[ ! -x $cl_dir/claude ]]; then
      fetch_pinned "$CLAUDE_URL" "$CLAUDE_SHA256" "$dl_dir/claude.tgz"
      install -d -m 0755 "$cl_dir"
      tar -xzf "$dl_dir/claude.tgz" -C "$cl_dir" --strip-components=1 --no-same-owner package/claude
      chmod 0755 "$cl_dir/claude"
    fi
    ln -sfn "$cl_dir/claude" /opt/orb/bin/claude
  fi
  if [[ ! -x /opt/orb/bin/pi ]]; then
    pi_dir=$TOOLS_DIR/pi/$PI_VERSION
    if [[ ! -x $pi_dir/pi ]]; then
      fetch_pinned "$PI_URL" "$PI_SHA256" "$dl_dir/pi.tgz"
      install -d -m 0755 "$pi_dir"
      tar -xzf "$dl_dir/pi.tgz" -C "$pi_dir" --strip-components=1 --no-same-owner
      chmod -R a+rX,go-w "$pi_dir"
      chmod 0755 "$pi_dir/pi"
    fi
    ln -sfn "$pi_dir/pi" /opt/orb/bin/pi
  fi
  rm -rf "$dl_dir"
  trap - EXIT
fi
# The node's AutoUpdate (as orbnode) installs later CLI bundles into $TOOLS_DIR; a root-owned
# tree makes every bundle install fail with permission denied (uruk, 1 Dec 2026).
if [[ -d $TOOLS_DIR ]]; then chown -R orbnode:orbnode "$TOOLS_DIR"; fi

# lean.ci pre-installs elan at /opt/elan instead of /opt/orb/elan. Link it into
# /opt/orb/elan and /opt/orb/bin when /opt/orb/elan/toolchains is absent.
if [[ ! -d /opt/orb/elan/toolchains && -d /opt/elan/toolchains ]]; then
  ln -sfn /opt/elan /opt/orb/elan
  for b in /opt/elan/bin/*; do
    [[ -x $b ]] || continue
    n=$(basename "$b")
    [[ -e /opt/orb/bin/$n ]] || ln -sfn "$b" "/opt/orb/bin/$n"
  done
fi

if [[ -x /opt/orb/bin/sandboxed-mcp && ! -e /usr/local/bin/sandboxed-mcp ]]; then
  ln -sfn /opt/orb/bin/sandboxed-mcp /usr/local/bin/sandboxed-mcp
fi

# lean.ci guests: the provider writes its cache settings for its own `runner`
# user (public values in /etc/profile.d/boost-vm.sh, the VM-scoped cache token in
# /home/runner/.boost-env; both are the provider's file names). Jobs run as
# `orbnode`, so copy only the LEANCI_* lines to a file that user's login shells
# source. Absent on other providers: this block then does nothing.
rm -f /etc/orb/leanci-env /etc/profile.d/zz-orb-leanci.sh
leanci_env=$(grep -hE "^export LEANCI_[A-Z0-9_]+='[^']*'$" \
  /etc/profile.d/boost-vm.sh /home/runner/.boost-env 2>/dev/null || true)
if [[ -n $leanci_env ]]; then
  ( umask 027; printf '%s\n' "$leanci_env" > /etc/orb/leanci-env )
  chown root:orbnode /etc/orb/leanci-env
  chmod 0751 /etc/orb
  chmod 0640 /etc/orb/leanci-env
  printf '%s\n' '[ -r /etc/orb/leanci-env ] && . /etc/orb/leanci-env' > /etc/profile.d/zz-orb-leanci.sh
  chmod 0644 /etc/profile.d/zz-orb-leanci.sh
fi

# Google Colab GPU runtimes keep libcuda.so.1 and libnvidia-ml.so.1 in
# /usr/lib64-nvidia outside /etc/ld.so.conf.d/. Register it in the system
# dynamic linker cache with 0644 permissions so nvidia-smi, PyTorch, JAX, and
# harness subprocesses find the NVIDIA driver libraries even when
# LD_LIBRARY_PATH is cleared.
if [[ -d /usr/lib64-nvidia ]]; then
  (
    umask 022
    mkdir -p /etc/ld.so.conf.d
    printf '%s\n' '/usr/lib64-nvidia' > /etc/ld.so.conf.d/99-colab-nvidia.conf
    chmod 0644 /etc/ld.so.conf.d/99-colab-nvidia.conf
    if command -v ldconfig >/dev/null 2>&1; then
      ldconfig
    fi
  )
fi

if [[ ! -d /run/systemd/system ]]; then
  # No systemd (a Colab runtime): run the node under a small restart loop,
  # detached from the provider's exec call. The enrolment file stays root-only;
  # the loop reads it without evaluating it, and hands the node its settings
  # through the environment, never on a command line.
  command -v setsid >/dev/null || { printf '%s\n' 'setsid is required without systemd' >&2; exit 1; }
  command -v setpriv >/dev/null || command -v runuser >/dev/null ||
    { printf '%s\n' 'setpriv or runuser is required without systemd' >&2; exit 1; }
  [[ -r /etc/ssl/certs/ca-certificates.crt ]] || { printf '%s\n' 'system CA bundle missing' >&2; exit 1; }
  cat > /opt/orb/bin/orb-node-supervise <<'SUPERVISE'
#!/usr/bin/env bash
set -u
umask 022
  node_env=(HOME=/var/lib/orb-node "PATH=/opt/orb/bin:/opt/elan/bin:${PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"
    SANDBOXED_NODE_WORK_DIR=/var/lib/orb-node/work SANDBOXED_NODE_CREDENTIAL_FILE=/var/lib/orb-node/node.cred
    SANDBOXED_NODE_BIND=127.0.0.1:3088 OPENCODE_TMPDIR=/tmp/opencode GIT_TERMINAL_PROMPT=0
    DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_AUTOUPDATE=1 CODEX_DISABLE_UPDATE_CHECK=1 NO_UPDATE_NOTIFIER=1
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt SSL_CERT_DIR=/etc/ssl/certs)
while IFS= read -r line; do
  [[ $line =~ ^([A-Z0-9_]+)=\"([^\"\\]*)\"$ ]] && node_env+=("${BASH_REMATCH[1]}=${BASH_REMATCH[2]}")
done < /etc/orb/enroll.env
# Accelerator settings only; nothing else from the runtime's environment.
# Fall back to PID 1's environment when sudo env_reset stripped them.
accel_re='^(NVIDIA_|CUDA_|TPU_|PJRT_|XRT_TPU_CONFIG$|LD_LIBRARY_PATH$|COLAB_GPU$|COLAB_TPU_ADDR$)'
declare -A seen_accel=()
while IFS= read -r name; do
  if [[ $name =~ $accel_re ]]; then
    node_env+=("$name=${!name}")
    seen_accel["$name"]=1
  fi
done < <(compgen -e)
if [[ -r /proc/1/environ ]]; then
  while IFS= read -r -d '' entry; do
    name=${entry%%=*}
    if [[ -n $name && $name != "$entry" && -z ${seen_accel["$name"]+x} && $name =~ $accel_re ]]; then
      node_env+=("$entry")
      seen_accel["$name"]=1
    fi
  done < /proc/1/environ
fi
cd /var/lib/orb-node || exit 1
while :; do
  (
    while IFS= read -r name; do unset "$name" 2>/dev/null || true; done < <(compgen -e)
    export "${node_env[@]}"
    if command -v setpriv >/dev/null; then
      exec setpriv --reuid=orbnode --regid=orbnode --init-groups /opt/orb/bin/sandboxed-node
    fi
    exec runuser -p -u orbnode -- /opt/orb/bin/sandboxed-node
  ) || :
  sleep 2
done
SUPERVISE
  chmod 0755 /opt/orb/bin/orb-node-supervise
  # Stop a previous loop only if that PID still is one; never signal PID 0 or 1.
  if [[ -r /run/orb-node-supervise.pid ]]; then
    old_pid=$(cat /run/orb-node-supervise.pid)
    if [[ $old_pid =~ ^[0-9]+$ ]] && (( old_pid > 1 )) &&
        tr '\0' ' ' < "/proc/$old_pid/cmdline" 2>/dev/null | grep -q 'orb-node-supervise'; then
      kill -- "-$old_pid" 2>/dev/null || true
    fi
  fi
  pkill -u orbnode -x sandboxed-node 2>/dev/null || true
  # The log lives where only root can create files, so the unprivileged node
  # cannot redirect root's writes with a symlink.
  : > /var/log/orb-node.log
  chmod 0640 /var/log/orb-node.log
  setsid nohup /opt/orb/bin/orb-node-supervise </dev/null >>/var/log/orb-node.log 2>&1 &
  printf '%s\n' "$!" > /run/orb-node-supervise.pid
  printf '%s\n' 'orb-node started without systemd; readiness requires a Core relay poll'
  exit 0
fi

# Preserve the image's PATH/toolchain/resource settings, while replacing only
# identity and executable settings. Bare provider images get a minimal unit.
if ! systemctl cat orb-node.service >/dev/null 2>&1; then
  cat > /etc/systemd/system/orb-node.service <<'UNIT'
[Unit]
Description=Orb managed worker (reverse relay)
After=network-online.target
Wants=network-online.target
[Service]
User=orbnode
Group=orbnode
WorkingDirectory=/var/lib/orb-node
Environment=HOME=/var/lib/orb-node
Environment=PATH=/opt/orb/bin:/opt/elan/bin:/usr/local/bin:/usr/bin:/bin
NoNewPrivileges=true
Restart=on-failure
RestartSec=2
[Install]
WantedBy=multi-user.target
UNIT
fi
mkdir -p /etc/systemd/system/orb-node.service.d
cat > /etc/systemd/system/orb-node.service.d/20-core-enrollment.conf <<'UNIT'
[Service]
EnvironmentFile=
EnvironmentFile=/etc/orb/enroll.env
Environment=SANDBOXED_NODE_WORK_DIR=/var/lib/orb-node/work
Environment=SANDBOXED_NODE_CREDENTIAL_FILE=/var/lib/orb-node/node.cred
Environment=SANDBOXED_NODE_BIND=127.0.0.1:3088
Environment=OPENCODE_TMPDIR=/tmp/opencode
Environment=GIT_TERMINAL_PROMPT=0
Environment=DISABLE_AUTOUPDATER=1
Environment=CLAUDE_CODE_DISABLE_AUTOUPDATE=1
Environment=CODEX_DISABLE_UPDATE_CHECK=1
Environment=NO_UPDATE_NOTIFIER=1
# The node links a static OpenSSL whose built-in CA directory does not exist in the
# guest; without the system bundle it cannot verify Core and never enrols.
Environment=SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
Environment=SSL_CERT_DIR=/etc/ssl/certs
ExecStart=
ExecStart=/opt/orb/bin/sandboxed-node
UNIT
uid_n=$(id -u orbnode)
printf 'Environment=XDG_RUNTIME_DIR=/run/user/%s\nEnvironment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/%s/bus\n' \
  "$uid_n" "$uid_n" >> /etc/systemd/system/orb-node.service.d/20-core-enrollment.conf
loginctl enable-linger orbnode
systemctl start "user@$uid_n.service"
for _ in $(seq 100); do
  [[ ! -S /run/user/$uid_n/bus ]] || break
  sleep 0.2
done
[[ -S /run/user/$uid_n/bus ]] || { printf '%s\n' 'managed user bus unavailable' >&2; exit 1; }
systemctl daemon-reload
systemctl enable --now orb-node.service >/dev/null
printf '%s\n' 'orb-node provisioning started; readiness requires a Core relay poll'
