#!/usr/bin/env bash
# Build the guest root filesystem (build/root.tar.gz) on a Linux arm64 host
# with Docker, instead of inside the iSH-ARM64 CLI on an Apple Silicon Mac.
#
#   Alpine 3.23 (aarch64) + Node.js 24 + @deepseek-ai/dsh 0.3 + pnpm (+ rebuilt node-pty)
#
# The app imports root.tar.gz with iSH's fakefs_import (a plain tar.gz with
# numeric owners and modes), so an archive of a real Alpine arm64 filesystem
# carries the same content scripts/build-rootfs.sh produces. What this path
# does not do is boot node under the emulator during the build; that check
# happens on the device.
#
# Usage: scripts/build-rootfs-docker.sh          (needs docker; arm64 host or binfmt/qemu)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
ISH_SRC="${ISH_SRC:-$ROOT/ish-arm64}"
OUT="${OUT:-$ROOT/build/root.tar.gz}"
WORK="${WORK:-$ROOT/build/rootfs-docker}"

# NODE_MAJOR=24 (Alpine 3.23) or 22 (Alpine 3.22, the Node iSH and MinisApp are tuned and AOT-recorded for).
NODE_MAJOR="${NODE_MAJOR:-24}"
if [ "$NODE_MAJOR" = 22 ]; then ALPINE_VER="${ALPINE_VER:-3.22}"; else ALPINE_VER="${ALPINE_VER:-3.23}"; fi
DSH_VERSION="${DSH_VERSION:-0.3.0-rc.4}"
PNPM_VERSION="${PNPM_VERSION:-10}"
IMAGE="alpine:${ALPINE_VER}"
NAME="dsh-ios-rootfs-$$"

log() { printf '\033[1;34m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

command -v docker >/dev/null || die "docker is required"
command -v python3 >/dev/null || die "python3 is required"

rm -rf "$WORK" && mkdir -p "$WORK/payload/usr/local/lib/dsh-ios" "$WORK/payload/lib" "$WORK/payload/ish" "$(dirname "$OUT")"

log "Payload: iSH node polyfills + overlay"
cp "$ISH_SRC"/app/RootfsPatch.bundle/files/lib/*.js "$WORK/payload/lib/"
# Record the overlay version so the app does not re-apply (and downgrade) the
# same RootfsPatch files on first launch.
python3 - "$ISH_SRC/app/RootfsPatch.bundle/manifest.plist" > "$WORK/payload/ish/overlay-version" <<'EOF'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    print(plistlib.load(f)['version'])
EOF
cp -R "$ROOT/rootfs/overlay/." "$WORK/payload/"
cp "$ROOT/rootfs/staging/package.json" "$WORK/payload/usr/local/lib/dsh-ios/package.json"
find "$WORK/payload" -name '._*' -delete

log "Guest build in $IMAGE (linux/arm64)"
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker create --platform linux/arm64 --name "$NAME" \
    -e DSH_VERSION="$DSH_VERSION" -e PNPM_VERSION="$PNPM_VERSION" -e NODE_MAJOR="$NODE_MAJOR" \
    "$IMAGE" /bin/sh /tmp/guest-build.sh >/dev/null
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT

cat > "$WORK/guest-build.sh" <<'GUEST'
set -eu
export HOME=/root
echo "== packages"
apk update >/dev/null
apk add --no-progress nodejs npm nodejs-dev python3 make g++ bash git curl openssh-client ca-certificates 2>&1 | tail -1
node -v; npm -v
# dsh needs Node ^24.22.3 || >=26.13.1
# dsh declares Node ^24.22.3 || >=26.13.1; NODE_MAJOR=22 is a deliberate exception (dsh 0.3
# boots, streams replies and runs tools on Node 22 — checked with a mock server).
node -e 'const want=Number(process.env.NODE_MAJOR); const a=Number(process.versions.node.split(".")[0]); if(a!==want){console.error("expected Node "+want+", got "+process.version); process.exit(1)}'


echo "== overlay"
cd / && tar xzf /tmp/payload.tgz
chmod +x /usr/local/bin/*

echo "== dsh ${DSH_VERSION}"
mkdir -p /tmp/stage && cd /tmp/stage
cp /usr/local/lib/dsh-ios/package.json .
npm install --no-audit --no-fund --ignore-scripts "@deepseek-ai/dsh@${DSH_VERSION}" 2>&1 | tail -2
# The glibc sharp build cannot load on Alpine, and the wasm fallback cannot
# run under the guest's jitless Node: keep only the musl/arm64 pair.
rm -rf node_modules/@img/sharp-linux-arm64 node_modules/@img/sharp-libvips-linux-arm64 node_modules/@img/sharp-wasm32
# koffi (FFI) crashes the emulated node: dsh's subprocess layer probes
# dlopen(NULL)+execve through it on Linux, and the call lands on a bogus
# address inside iSH (SIGILL, pc=0x69850 from koffi.node). Every koffi user in
# dsh either targets Windows or treats a failed require as "native path
# unavailable" and falls back to child_process, so leaving koffi out is safe.
rm -rf node_modules/koffi node_modules/@koromix
rm -rf /usr/local/lib/node_modules/@deepseek-ai /usr/local/lib/node_modules/node-pty
mkdir -p /usr/local/lib/node_modules
cp -a node_modules/. /usr/local/lib/node_modules/
cp package-lock.json /usr/local/lib/dsh-ios/package-lock.json
cd / && rm -rf /tmp/stage
chmod +x /usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js
ln -sf ../lib/node_modules/@deepseek-ai/dsh/lib/bin.js /usr/local/bin/dsh

echo "== node-pty for musl"
cd /usr/local/lib/node_modules/node-pty
rm -rf build prebuilds
npx --yes node-gyp rebuild --nodedir=/usr 2>&1 | tail -1
test -f build/Release/pty.node
cd /

echo "== pnpm ${PNPM_VERSION} (dsh plugin manager)"
npm install -g --no-audit --no-fund "pnpm@${PNPM_VERSION}" 2>&1 | tail -1
pnpm --version

echo "== web profile seed"
DSH="node --expose-internals /usr/local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js"
$DSH --version
$DSH --profile web --patch /usr/local/share/dsh/ios.patch.yml --dump-config >/dev/null
install -m 0644 /usr/local/share/dsh/cordis.patch.yml /root/.dsh/profiles/web/cordis.patch.yml
touch /root/.dsh/profiles/web/.dsh-ios-seeded /root/.dsh/.dsh-ios-home-migrated
mkdir -p /root/workspace

echo "== slim down"
apk del --no-progress nodejs-dev python3 make g++ >/dev/null 2>&1 || true
apk add --no-progress libstdc++ libgcc >/dev/null
rm -rf /root/.npm /root/.cache /root/.local/share/pnpm/store /var/cache/apk/* /usr/local/lib/node_modules/node-pty/build/Release/obj.target
printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > /etc/resolv.conf.dsh-ios
cat > /etc/motd <<'MOTD'
欢迎使用 DSH 内置的 Alpine Linux！

常用命令：
  apk add <软件包>     安装软件（apk search 可搜索）
  dsh --version        查看 DeepSeek Harness 版本
  cd ~/workspace       DSH 的工作目录

这个终端和 DSH 共用同一个 Linux 环境。

MOTD
echo "guest node: $(node -v), dsh: $($DSH --version), pnpm: $(pnpm --version)"
du -sh /usr/local/lib/node_modules
rm -rf /tmp/* 2>/dev/null || true
GUEST

tar czf "$WORK/payload.tgz" -C "$WORK/payload" .
docker cp "$WORK/guest-build.sh" "$NAME:/tmp/guest-build.sh"
docker cp "$WORK/payload.tgz" "$NAME:/tmp/payload.tgz"
docker start -a "$NAME"

log "Export root.tar.gz"
# Extract as root so owners, modes and device nodes survive the round trip.
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO=sudo
$SUDO rm -rf "$WORK/fs" && mkdir -p "$WORK/fs"
docker export "$NAME" | $SUDO tar -x -C "$WORK/fs" --numeric-owner --same-owner --same-permissions
# Docker-managed files: empty them the way the Alpine minirootfs ships them.
$SUDO rm -f "$WORK/fs/.dockerenv"
$SUDO mv "$WORK/fs/etc/resolv.conf.dsh-ios" "$WORK/fs/etc/resolv.conf"
printf 'localhost\n' | $SUDO tee "$WORK/fs/etc/hostname" >/dev/null
printf '127.0.0.1\tlocalhost localhost.localdomain\n::1\t\tlocalhost localhost.localdomain\n' | $SUDO tee "$WORK/fs/etc/hosts" >/dev/null
for d in dev proc sys tmp run; do $SUDO rm -rf "$WORK/fs/$d"; $SUDO mkdir -p "$WORK/fs/$d"; done
$SUDO chmod 1777 "$WORK/fs/tmp"
rm -f "$OUT"
$SUDO tar czf "$OUT" -C "$WORK/fs" --numeric-owner .
$SUDO chown "$(id -u):$(id -g)" "$OUT"
ls -lh "$OUT"
sha256sum "$OUT" | tee "$OUT.sha256"
log "Done: $OUT"
