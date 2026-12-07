#!/usr/bin/env bash
# Build and package KuroCat for UOS 20 x86_64 (glibc <= 2.28, GTK3/WebKitGTK 4.0).
# Run inside a Debian 10 / UOS 20 compatible build environment with dependencies installed.
# Usage: scripts/build-uos20-x64.sh [release_tag]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PKG_VER="$(node -p "require('./package.json').version" 2>/dev/null || grep -m1 '^version' src-kylin/Cargo.toml | cut -d'\"' -f2)"
TAG="${1:-v${PKG_VER}}"
BIN_PATH="${KUROCAT_UOS_BIN:-$ROOT_DIR/src-kylin/target/release/KuroCat}"
OUT_DIR="${KUROCAT_UOS_OUT_DIR:-$ROOT_DIR}"

if [[ "$(uname -m)" != "x86_64" ]]; then
  echo "ERROR: expected x86_64 build host, got $(uname -m)" >&2
  exit 1
fi
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: release binary not found at $BIN_PATH" >&2
  exit 1
fi

DEB_ARCH=amd64

echo '=== Verify GTK/WebKitGTK ABI ==='
LDD_OUT="$(ldd "$BIN_PATH")"
echo "$LDD_OUT"
if echo "$LDD_OUT" | grep -qE 'not found|libwebkit2gtk-4\.1|libsoup-3\.0|libssl\.so\.3'; then
  echo 'ERROR: missing or unsupported dynamic library (expected WebKitGTK 4.0 / libsoup2 stack)' >&2
  exit 1
fi
if ! echo "$LDD_OUT" | grep -q 'libwebkit2gtk-4\.0'; then
  echo 'ERROR: expected libwebkit2gtk-4.0 linkage not found' >&2
  exit 1
fi

echo '=== Verify max GLIBC symbol <= 2.28 ==='
MAX_GLIBC="$(objdump -T "$BIN_PATH" | grep -oE 'GLIBC_[0-9]+\.[0-9]+(\.[0-9]+)?' | sort -Vu | tail -n 1 || true)"
echo "Max GLIBC required: ${MAX_GLIBC:-none}"
if [[ -n "$MAX_GLIBC" ]]; then
  MAX_VER="${MAX_GLIBC#GLIBC_}"
  if ! dpkg --compare-versions "$MAX_VER" le '2.28'; then
    echo "ERROR: binary requires $MAX_GLIBC (> GLIBC_2.28); build in a glibc 2.28 environment" >&2
    exit 1
  fi
fi

echo '=== Smoke-test CLI and MCP stdio ==='
"$BIN_PATH" --version
RESP="$(printf '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"uos20-ci\",\"version\":\"1\"}}}\n' | "$BIN_PATH" --mcp)"
echo "$RESP"
echo "$RESP" | grep -q '"name":"kurocat"'

echo '=== Assemble Debian package (.deb) ==='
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
Comment=Desktop typing and mouse companion for UOS 20 x86_64
Comment[zh_CN]=UOS 20 x86_64 桌面打字伴侣猫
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
Maintainer: KuroCat contributors
Homepage: https://kurocat.org
Depends: libwebkit2gtk-4.0-37, libgtk-3-0
Recommends: libappindicator3-1 | libayatana-appindicator3-1
Description: KuroCat desktop companion for UOS 20 x86_64
 Native GTK3 and WebKitGTK 4.0 build targeting glibc 2.28.
EOF
chmod 0644 "$STAGE_DIR/DEBIAN/control"
mkdir -p "$OUT_DIR"
OUT_DEB="$OUT_DIR/KuroCat-${TAG}-uos20-x86_64.deb"
dpkg-deb --root-owner-group --build "$STAGE_DIR" "$OUT_DEB"
echo "=== Built: $OUT_DEB ==="
dpkg-deb -I "$OUT_DEB"
ls -lh "$OUT_DEB"
