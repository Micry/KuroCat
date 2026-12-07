#!/usr/bin/env bash
# Package and verify the UOS 20 x64 / Ubuntu 20.04 (glibc 2.31 + GTK3 + WebKitGTK-4.0) .deb
#
# UOS 20 x64 uses the same glibc 2.31 baseline as Ubuntu 20.04 / Kylin V10 SP1 x64,
# so the existing src-kylin Rust codebase (GTK3 + WebKitGTK-4.0) is directly compatible.
#
# Usage:
#   scripts/build-uos20-x64-deb.sh [release_tag] [arch]
#   KUROCAT_UOS20_BIN=/path/to/KuroCat scripts/build-uos20-x64-deb.sh [release_tag]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PKG_VER="$(node -p "require('./package.json').version" 2>/dev/null || grep -m1 '^version' src-kylin/Cargo.toml | cut -d'"' -f2)"
TAG="${1:-v${PKG_VER}}"
RAW_ARCH="${2:-$(dpkg --print-architecture 2>/dev/null || uname -m)}"

case "$RAW_ARCH" in
  amd64|x86_64) DEB_ARCH="amd64" ;;
  *) DEB_ARCH="$RAW_ARCH" ;;
esac

BIN_PATH="${KUROCAT_UOS20_BIN:-$ROOT_DIR/src-kylin/target/release/KuroCat}"
OUT_DIR="${KUROCAT_UOS20_OUT_DIR:-$ROOT_DIR}"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: release binary not found at $BIN_PATH" >&2
  echo "Build it first: cargo build --release --manifest-path src-kylin/Cargo.toml" >&2
  exit 1
fi

echo "=== [1/4] Inspect ELF dynamic libraries ==="
LDD_OUT="$(ldd "$BIN_PATH")"
echo "$LDD_OUT"

if echo "$LDD_OUT" | grep -qE 'libwebkit2gtk-4\.1|libsoup-3\.0|libssl\.so\.3'; then
  echo "ERROR: Forbidden modern ABI library linked into UOS 20 x64 binary!" >&2
  exit 1
fi
if ! echo "$LDD_OUT" | grep -q 'libwebkit2gtk-4\.0'; then
  echo "ERROR: Expected libwebkit2gtk-4.0 linkage not found!" >&2
  exit 1
fi

echo "=== [2/4] Verify max GLIBC symbol <= 2.31 ==="
MAX_GLIBC="$(objdump -T "$BIN_PATH" | grep -oE 'GLIBC_[0-9]+\.[0-9]+(\.[0-9]+)?' | sort -Vu | tail -n 1 || true)"
echo "Max GLIBC required: ${MAX_GLIBC:-none}"
if [[ -n "$MAX_GLIBC" ]]; then
  MAX_VER="${MAX_GLIBC#GLIBC_}"
  if ! dpkg --compare-versions "$MAX_VER" le "2.31"; then
    echo "ERROR: Binary requires $MAX_GLIBC (> GLIBC_2.31); build inside Ubuntu 20.04 container!" >&2
    exit 1
  fi
fi

echo "=== [3/4] Smoke-test --version & --mcp stdio ==="
"$BIN_PATH" --version
RESP="$(printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"uos20-ci","version":"1"}}}\n' | "$BIN_PATH" --mcp)"
echo "$RESP"
echo "$RESP" | grep -q '"name":"kurocat"'

echo "=== [4/4] Assemble Debian package (.deb) for UOS 20 x64 ==="
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p \
  "$STAGE_DIR/DEBIAN" \
  "$STAGE_DIR/usr/bin" \
  "$STAGE_DIR/usr/share/applications" \
  "$STAGE_DIR/usr/share/icons/hicolor/32x32/apps" \
  "$STAGE_DIR/usr/share/icons/hicolor/128x128/apps" \
  "$STAGE_DIR/usr/share/icons/hicolor/256x256/apps"

install -m 0755 "$BIN_PATH" "$STAGE_DIR/usr/bin/KuroCat"
install -m 0644 "$ROOT_DIR/src-tauri/icons/32x32.png" "$STAGE_DIR/usr/share/icons/hicolor/32x32/apps/kurocat.png"
install -m 0644 "$ROOT_DIR/src-tauri/icons/128x128.png" "$STAGE_DIR/usr/share/icons/hicolor/128x128/apps/kurocat.png"
install -m 0644 "$ROOT_DIR/src-tauri/icons/128x128@2x.png" "$STAGE_DIR/usr/share/icons/hicolor/256x256/apps/kurocat.png"

cat > "$STAGE_DIR/usr/share/applications/KuroCat.desktop" <<'EOF'
[Desktop Entry]
Name=KuroCat
Name[zh_CN]=KuroCat 小黑猫
Comment=Minimalist desktop cat typing & mouse companion (UOS 20 x64 edition)
Comment[zh_CN]=极简轻量桌面打字伴侣猫（统信 UOS 20 x64 兼容版）
Exec=/usr/bin/KuroCat
Icon=kurocat
Terminal=false
Type=Application
Categories=Utility;Amusement;
StartupNotify=false
EOF
chmod 0644 "$STAGE_DIR/usr/share/applications/KuroCat.desktop"

INSTALLED_KB="$(du -sk "$STAGE_DIR/usr" | cut -f1)"

cat > "$STAGE_DIR/DEBIAN/control" <<EOF
Package: kuro-cat-pet
Version: ${PKG_VER}
Section: utility
Priority: optional
Architecture: ${DEB_ARCH}
Installed-Size: ${INSTALLED_KB}
Maintainer: Kevin Hao <kurocat@kurocat.org>
Homepage: https://kurocat.org
Depends: libwebkit2gtk-4.0-37, libgtk-3-0
Recommends: libappindicator3-1 | libayatana-appindicator3-1
Description: KuroCat desktop cat typing & mouse companion (UOS 20 x64 / Ubuntu 20.04)
  Native GTK3 + WebKitGTK-4.0 (glibc 2.31) build tailored for UnionTech UOS 20 x64
  and Ubuntu 20.04 Linux desktops.
EOF
chmod 0644 "$STAGE_DIR/DEBIAN/control"

OUT_DEB="$OUT_DIR/KuroCat-${TAG}-uos20-x64.deb"
mkdir -p "$OUT_DIR"
dpkg-deb --root-owner-group --build "$STAGE_DIR" "$OUT_DEB"
echo "=== Built: $OUT_DEB ==="
dpkg-deb -I "$OUT_DEB"
ls -lh "$OUT_DEB"
