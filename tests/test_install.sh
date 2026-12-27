#!/usr/bin/env bash
# Full automated test pipeline for luci-app-lte-stick.
#
#   1. Obtain/cache the OpenWrt 21.02 SDK (x86/64) - same base as the
#      GL.iNet MT3000 firmware - and verify the package Makefile with
#      `make package/<pkg>/check` + `make package/<pkg>/compile`.
#   2. Build the install artifact with ./build-ipk.sh (deterministic,
#      GL.iNet/21.02 feed conventions; the SDK step validates the
#      buildroot Makefile, the container test uses the fast artifact).
#   3. Run a real install/uninstall test in a clean openwrt/rootfs
#      Docker container (x86-64, 21.02) via tests/verify_install.sh.
#
# Runs locally and in CI (GitHub Actions) without manual intervention.
#
# Environment overrides:
#   OPENWRT_RELEASE  OpenWrt point release (default 21.02.7)
#   CACHE_DIR        SDK/download cache dir (default ~/.cache/luci-app-lte-stick)
#   OUT_DIR          artifact output dir  (default <repo>/out-test)
#   SKIP_SDK_BUILD=1 skip the SDK build/check phase (fast iteration)
#   SKIP_DOCKER=1    skip the container install test
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PKG_NAME=luci-app-lte-stick
# The release workflow may pass an empty PKG_VERSION/PKG_RELEASE (unset
# workflow_call input); treat empty as unset so build-ipk.sh and the
# Makefile "?=" defaults apply instead of building a versionless package.
[ -n "${PKG_VERSION:-}" ] || unset PKG_VERSION
[ -n "${PKG_RELEASE:-}" ] || unset PKG_RELEASE
OPENWRT_RELEASE=${OPENWRT_RELEASE:-21.02.7}
OPENWRT_SERIES=${OPENWRT_RELEASE%.*}          # 21.02
CACHE_DIR=${CACHE_DIR:-"$HOME/.cache/$PKG_NAME"}
OUT_DIR=${OUT_DIR:-"$ROOT/out-test"}
SKIP_SDK_BUILD=${SKIP_SDK_BUILD:-0}
SKIP_DOCKER=${SKIP_DOCKER:-0}
SDK_TARGET_URL="https://downloads.openwrt.org/releases/$OPENWRT_RELEASE/targets/x86/64"

log()  { printf '\n=== %s ===\n' "$*"; }
die()  { printf 'FATAL: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

log "preflight"
for c in curl tar xz make git; do need "$c"; done
if [ "$SKIP_DOCKER" != 1 ]; then
	need docker
	if ! docker info >/dev/null 2>&1; then
		echo "hint: docker daemon not reachable. On Debian/Ubuntu:"
		echo "  sudo usermod -aG docker \$USER   (then log out/in once)"
		die "docker not usable (socket permission denied?)"
	fi
fi
mkdir -p "$OUT_DIR" "$CACHE_DIR"
printf 'release=%s series=%s cache=%s out=%s skip_sdk=%s skip_docker=%s\n' \
	"$OPENWRT_RELEASE" "$OPENWRT_SERIES" "$CACHE_DIR" "$OUT_DIR" \
	"$SKIP_SDK_BUILD" "$SKIP_DOCKER"

# --------------------------------------------------------------------------
if [ "$SKIP_SDK_BUILD" != 1 ]; then
log "host prerequisites (GNU awk + ncurses, required by the OpenWrt buildroot)"
MISSING=""
if ! awk --version 2>/dev/null | grep -qi 'GNU'; then
	MISSING="$MISSING gawk"
fi
if [ ! -f /usr/include/ncurses.h ] && [ ! -f /usr/include/curses.h ] \
	&& ! ldconfig -p 2>/dev/null | grep -q 'libncurses\.so '; then
	MISSING="$MISSING ncurses-dev"
fi
if [ -n "$MISSING" ]; then
	echo "missing:$MISSING - trying to install automatically"
	APT_PKGS=""
	if command -v apt-get >/dev/null 2>&1; then
		APT_PKGS="gawk libncurses-dev"
	elif command -v pacman >/dev/null 2>&1; then
		APT_PKGS="gawk ncurses"
	elif command -v dnf >/dev/null 2>&1; then
		APT_PKGS="gawk ncurses-devel"
	fi
	if [ -n "$APT_PKGS" ] && { [ "$(id -u)" = 0 ] || sudo -n true 2>/dev/null; }; then
		if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO="sudo"; fi
		# shellcheck disable=SC2086
		$SUDO apt-get update -qq && $SUDO apt-get install -y $APT_PKGS \
			|| die "automatic install of [$APT_PKGS] failed"
	else
		echo "hint - install manually:"
		echo "  Debian/Ubuntu: sudo apt-get install gawk libncurses-dev"
		echo "  Arch:          sudo pacman -S gawk ncurses"
		echo "  Fedora:        sudo dnf install gawk ncurses-devel"
		die "missing build prerequisites:$MISSING"
	fi
	# re-check
	awk --version 2>/dev/null | grep -qi 'GNU' || die "gawk still missing"
fi
echo "prerequisites ok"
fi

# --------------------------------------------------------------------------
log "SDK: locate + download + extract (cached in $CACHE_DIR)"
SDK_DIR="$CACHE_DIR/openwrt-sdk-$OPENWRT_RELEASE-x86-64"
STAMP="$SDK_DIR/.pkgtest-feeds-ready"

if [ ! -d "$SDK_DIR" ]; then
	# Derive the exact SDK filename from the remote sha256sums file so the
	# script keeps working for other 21.02.x point releases.
	SUMS=$(curl -fsSL "$SDK_TARGET_URL/sha256sums")
	SDK_LINE=$(printf '%s\n' "$SUMS" | grep "openwrt-sdk-$OPENWRT_RELEASE-x86-64" | head -n1 || true)
	[ -n "$SDK_LINE" ] || die "no x86-64 SDK listed for $OPENWRT_RELEASE"
	SDK_SHA=$(printf '%s' "$SDK_LINE" | awk '{print $1}')
	# sha256sums uses "hash *filename" (the * marks binary mode) - strip it
	SDK_FILE=$(printf '%s' "$SDK_LINE" | awk '{print $2}' | sed 's/^\*//')

	curl -fL --retry 3 -o "$CACHE_DIR/$SDK_FILE" "$SDK_TARGET_URL/$SDK_FILE"
	echo "$SDK_SHA  $CACHE_DIR/$SDK_FILE" | sha256sum -c - || die "SDK sha256 mismatch"

	tmpx=$(mktemp -d "$CACHE_DIR/extract.XXXXXX")
	tar xf "$CACHE_DIR/$SDK_FILE" -C "$tmpx" --strip-components=1 \
		|| die "SDK extraction failed"
	mv "$tmpx" "$SDK_DIR"
fi
[ -f "$SDK_DIR/Makefile" ] || die "SDK dir incomplete: $SDK_DIR"

# --------------------------------------------------------------------------
if [ "$SKIP_SDK_BUILD" != 1 ]; then
	log "SDK: feeds (pinned to openwrt-$OPENWRT_SERIES)"
	cd "$SDK_DIR"
	if [ ! -f "$STAMP" ]; then
		# Keep only the feeds we need (packages + luci) and pin them to
		# the release branch; the full default set is slow to clone.
		cp feeds.conf.default feeds.conf.default.orig 2>/dev/null || true
		cat > feeds.conf <<EOF
src-git packages https://git.openwrt.org/feed/packages.git;openwrt-$OPENWRT_SERIES
src-git luci https://git.openwrt.org/project/luci.git;openwrt-$OPENWRT_SERIES
EOF
		./scripts/feeds update -a
		touch "$STAMP"
	else
		echo "feeds already prepared (stamp present)"
	fi
	# IMPORTANT: do NOT run "scripts/feeds install" here. It would symlink
	# the dependency packages (luci-base, rpcd, cgi-io, lucihttp, ...) into
	# package/, and "make package/<pkg>/compile" would then try to build
	# them - which cannot complete inside an SDK (main-repo packages like
	# rpcd/libubus are absent, their cmake builds clash with modern host
	# cmake). The package itself is pure Lua/shell with no compiled code,
	# so building it standalone is valid; real dependency resolution is
	# verified by opkg in the container test below (hybrid strategy).
	rm -rf "$SDK_DIR/package/feeds"

	log "SDK: configure (non-interactive defconfig)"
	# Without a .config, a make target may launch the interactive
	# menuconfig and hang forever in CI - create the default config first.
	cd "$SDK_DIR"
	[ -f .config ] || make defconfig >/dev/null

	log "SDK: stage local package"
	PKG_DST="$SDK_DIR/package/$PKG_NAME"
	rm -rf "$PKG_DST"
	mkdir -p "$PKG_DST"
	cp "$ROOT/Makefile" "$PKG_DST/"
	cp -a "$ROOT/luasrc" "$ROOT/root" "$PKG_DST/"

	log "SDK: make package/$PKG_NAME/check"
	# "check" is not a guaranteed buildroot target; treat "no rule" as a
	# soft skip (the container test performs the real Lua checks), but
	# fail on any other error.
	set +e
	timeout 1800 make "package/$PKG_NAME/check" >"$OUT_DIR/sdk-check.log" 2>&1
	CHECK_RC=$?
	set -e
	if [ $CHECK_RC -eq 0 ]; then
		echo "check target passed (log: $OUT_DIR/sdk-check.log)"
	elif grep -q "No rule to make target" "$OUT_DIR/sdk-check.log"; then
		echo "NOTE: target package/$PKG_NAME/check does not exist in this"
		echo "      buildroot - falling back to host-side lua syntax check."
		if command -v luac >/dev/null 2>&1; then
			find "$ROOT/luasrc" -name '*.lua' -exec luac -p {} + \
				&& echo "host luac -p: all lua files ok" \
				|| die "host lua syntax check failed"
		else
			echo "      no luac on host - skipped (covered in container)"
		fi
	else
		cat "$OUT_DIR/sdk-check.log" >&2
		die "make package/$PKG_NAME/check failed (see $OUT_DIR/sdk-check.log)"
	fi

	log "SDK: make package/$PKG_NAME/compile"
	# clean first so changes in the repo are always picked up (the package
	# is stamp-driven and has no source hashes of its own)
	make "package/$PKG_NAME/clean" >/dev/null 2>&1 || true
	timeout 7200 make -j"$(nproc)" "package/$PKG_NAME/compile" \
		>"$OUT_DIR/sdk-compile.log" 2>&1 \
		|| { tail -n 40 "$OUT_DIR/sdk-compile.log" >&2; die "SDK compile failed"; }
	echo "SDK compile OK (log: $OUT_DIR/sdk-compile.log)"

	SDK_IPK=$(find "$SDK_DIR/bin/packages" -name "${PKG_NAME}_*.ipk" 2>/dev/null | head -n1)
	if [ -n "$SDK_IPK" ]; then
		mkdir -p "$OUT_DIR/sdk"
		cp "$SDK_IPK" "$OUT_DIR/sdk/"
		echo "SDK-built package: $OUT_DIR/sdk/$(basename "$SDK_IPK")"
	else
		echo "WARN: no SDK-built .ipk found under $SDK_DIR/bin/packages" >&2
	fi
else
	log "SDK build skipped (SKIP_SDK_BUILD=1)"
fi

# --------------------------------------------------------------------------
log "build install artifact via build-ipk.sh"
sh "$ROOT/build-ipk.sh" "$OUT_DIR"
IPK=$(ls "$OUT_DIR"/*.ipk 2>/dev/null | head -n1)
[ -n "$IPK" ] || die "build-ipk.sh produced no .ipk in $OUT_DIR"

# --------------------------------------------------------------------------
log "build opkg feed index (Packages / Packages.gz) + structural check"
sh "$ROOT/scripts/make-feed-index.sh" "$OUT_DIR" "$OUT_DIR"
# Every stanza must point at a real file with matching size/sha256 - this
# catches index bugs before the container test (and before publishing).
awk -v dir="$OUT_DIR" '
	/^Filename: / { fn = $2 }
	/^Size: /     { sz = $2 }
	/^SHA256: /   { sha = $2
		cmd = "sha256sum \"" dir "/" fn "\" 2>/dev/null | cut -d\" \" -f1"
		cmd | getline got; close(cmd)
		if (got != sha) { printf "FATAL: %s: sha256 mismatch (index %s, file %s)\n", fn, sha, got > "/dev/stderr"; exit 1 }
		cmd = "wc -c < \"" dir "/" fn "\" | tr -d \" \""
		cmd | getline gotsz; close(cmd)
		if (gotsz != sz) { printf "FATAL: %s: size mismatch (index %s, file %s)\n", fn, sz, gotsz > "/dev/stderr"; exit 1 }
		print "index entry ok: " fn
	 }
' "$OUT_DIR/Packages" || die "feed index structural check failed"

# --------------------------------------------------------------------------
if [ "$SKIP_DOCKER" != 1 ]; then
	log "Docker: install test in openwrt/rootfs:x86_64-$OPENWRT_RELEASE"
	docker run --rm \
		--platform linux/amd64 \
		-v "$OUT_DIR:/packages:ro" \
		-v "$ROOT/tests/verify_install.sh:/verify_install.sh:ro" \
		-e OPENWRT_RELEASE="$OPENWRT_RELEASE" \
		"openwrt/rootfs:x86_64-$OPENWRT_RELEASE" \
		/bin/sh /verify_install.sh /packages \
		|| die "container install test failed"
else
	log "Docker test skipped (SKIP_DOCKER=1)"
fi

log "SUMMARY"
echo "artifact: $IPK"
if [ -n "${SDK_IPK:-}" ]; then
	echo "SDK package: $OUT_DIR/sdk/$(basename "$SDK_IPK")"
fi
echo "logs: $OUT_DIR/sdk-check.log $OUT_DIR/sdk-compile.log"
echo "ALL PIPELINE TESTS PASSED"