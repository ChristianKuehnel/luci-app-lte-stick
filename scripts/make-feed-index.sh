#!/bin/sh
# Build an opkg feed index (Packages + Packages.gz) from a directory that
# contains .ipk files. Used by the release workflow to turn the build
# artifacts into a signed opkg repository (see docs/opkg-feed.md).
#
# Why not opkg-make-index (opkg-utils)?
#  - our .ipk files use the gzip-wrapped tar container (GL.iNet / 21.02
#    feed convention), not the classic "ar" archive; opkg-utils only
#    handles the ar container.
#  - opkg-utils is not packaged for Ubuntu (the CI runners).
# The Packages index is just control-file stanzas plus Filename/Size/SHA256,
# so we read ./control straight out of each package. (As a fallback, classic
# ar-containers - e.g. SDK-built packages - are supported via "ar p".)
#
# Usage: make-feed-index.sh <ipk-dir> <out-dir>
# Writes: <out-dir>/Packages  and  <out-dir>/Packages.gz
#
# Signature: the release workflow signs the UNCOMPRESSED Packages file
# ("usign -S -m Packages"); opkg verifies "zcat Packages.gz" against
# Packages.sig (see opkg-key verify on the router). So sign AFTER this
# script and do not touch Packages afterwards.
set -eu

SRC=${1:?usage: make-feed-index.sh <ipk-dir> <out-dir>}
OUT=${2:?usage: make-feed-index.sh <ipk-dir> <out-dir>}
[ -d "$SRC" ] || { echo "make-feed-index: no such directory: $SRC" >&2; exit 1; }
mkdir -p "$OUT"

TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT

# deterministic order
IPKS=$(ls "$SRC"/*.ipk 2>/dev/null | sort || true)
if [ -z "$IPKS" ]; then
	echo "make-feed-index: no .ipk files in $SRC" >&2
	exit 1
fi

count=0
for ipk in $IPKS; do
	name=$(basename "$ipk")

	# control member: gzip-tar container first, classic ar as fallback
	control=$(tar -xzOf "$ipk" ./control.tar.gz 2>/dev/null | tar -xzO ./control 2>/dev/null) || control=
	if [ -z "$control" ]; then
		control=$(ar p "$ipk" control.tar.gz 2>/dev/null | tar -xzO ./control 2>/dev/null) || control=
	fi
	[ -n "$control" ] || {
		echo "make-feed-index: cannot read control from $name" >&2
		exit 1
	}

	size=$(wc -c <"$ipk" | tr -d ' ')
	sha=$(sha256sum "$ipk" | awk '{print $1}')

	printf '%s\n' "$control" >>"$TMP"
	printf 'Filename: %s\nSize: %s\nSHA256: %s\n\n' "$name" "$size" "$sha" >>"$TMP"
	count=$((count + 1))
done

cp "$TMP" "$OUT/Packages"
gzip -9nc "$OUT/Packages" >"$OUT/Packages.gz"

echo "make-feed-index: $count package(s) -> $OUT/Packages, $OUT/Packages.gz"