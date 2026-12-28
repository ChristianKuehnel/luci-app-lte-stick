#!/bin/sh
# Build a .ipk for luci-app-lte-stick without the OpenWrt buildroot.
# The package is pure Lua/shell (no compiled code).
#
# Layout matches the GL.iNet / OpenWrt 21.02 feed conventions:
#   - outer archive: plain tar containing
#       ./debian-binary  ./data.tar.gz  ./control.tar.gz
#   - control.tar.gz: ./control plus maintainer scripts at the TOP
#     LEVEL (./postinst, ...) — not in a CONTROL/ directory
#
# Usage: ./build-ipk.sh [output-dir]
#
# Version: taken from the environment (PKG_VERSION / PKG_RELEASE) so the
# release workflow can drive it from the git tag; falls back to the values
# below for plain local builds. Keep in sync with the Makefile.
set -e

PKG_NAME="luci-app-lte-stick"
PKG_VERSION="${PKG_VERSION:-1.0.3}"
PKG_RELEASE="${PKG_RELEASE:-1}"
OUT_DIR="${1:-out}"

HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# --- control.tar.gz ---
CTRL="$WORK/control"
mkdir -p "$CTRL"
cat > "$CTRL/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION-r$PKG_RELEASE
Depends: luci-base, luci-lib-jsonc, curl, lua
Architecture: all
Installed-Size: $(( $(du -sk "$HERE/luasrc" "$HERE/root" | awk '{s+=$1} END {print s}') ))
Section: luci
Priority: optional
Maintainer: Christian Kühnel <christian.kuehnel@gmail.com>
License: GPL-3.0-or-later
Conffiles:
 /etc/config/lte-stick $(md5sum "$HERE/root/etc/config/lte-stick" | sed 's/ .*//')
Description: ZTE LTE/USB stick status monitor (RSRP, PPP status)
 LuCI app that shows the cellular status of a ZTE USB LTE stick
 (ZTE "goform" web API): LTE registration, RSRP signal quality,
 PPP status and an end-to-end ping. Includes a collectd exec
 script for graphing with luci-app-statistics.
EOF

cat > "$CTRL/postinst" <<'EOF'
#!/bin/sh
chmod 600 /etc/config/lte-stick 2>/dev/null
rm -f /tmp/luci-indexcache /tmp/luci-*cache* 2>/dev/null
exit 0
EOF
chmod 0755 "$CTRL/postinst"

# members: ./ ./control ./postinst (like the feed packages)
( cd "$CTRL" && tar czf "$WORK/control.tar.gz" . )

# --- data.tar.gz ---
DATA="$WORK/data"
mkdir -p "$DATA"
cp -a "$HERE/luasrc/." "$DATA/" 2>/dev/null || true
# luasrc/* belongs under /usr/lib/lua/luci/
mkdir -p "$DATA/usr/lib/lua/luci"
for d in controller model view lte_stick; do
	[ -d "$DATA/$d" ] && mv "$DATA/$d" "$DATA/usr/lib/lua/luci/"
done
cp -a "$HERE/root/." "$DATA/"
# normalize data file modes (the repo carries 0664; official builds ship
# 0644) - must run before the executable/conffile chmods below
find "$DATA" -type f -exec chmod 0644 {} +
chmod 0755 "$DATA/usr/libexec/lte-stick-exec"
chmod 0755 "$DATA/etc/uci-defaults/99-lte-stick" 2>/dev/null || true
chmod 0600 "$DATA/etc/config/lte-stick"

( cd "$DATA" && tar czf "$WORK/data.tar.gz" . )

# --- assemble ipk ---
# Format (verified byte-for-byte against the official OpenWrt feed and
# the GL.iNet feed): gzip-compressed tar containing, in this order:
#   ./debian-binary  ./data.tar.gz  ./control.tar.gz
# NOTE: NOT the classic ar container — this opkg rejects plain ar AND
# plain tar ("Malformed package file"); the gzip wrapper is required.
mkdir -p "$OUT_DIR"
IPK_ABS="$(cd "$OUT_DIR" && pwd)/${PKG_NAME}_${PKG_VERSION}-r${PKG_RELEASE}_all.ipk"
( cd "$WORK"
	printf '2.0\n' > debian-binary
	tar cf - --owner=0 --group=0 \
		./debian-binary ./data.tar.gz ./control.tar.gz | gzip -n > "$IPK_ABS" )

echo "built: $IPK_ABS"
