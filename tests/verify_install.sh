#!/bin/sh
# In-container verification for luci-app-lte-stick.
#
# Runs INSIDE the openwrt/rootfs Docker container (BusyBox ash, POSIX sh).
# Installs the package with opkg (including dependencies from the official
# 21.02 repositories), then verifies files/permissions, Lua syntax and
# require-ability, and finally removes the package again.
#
# Usage (inside container): sh /verify_install.sh [pkg-dir]
# Env: OPENWRT_RELEASE (default 21.02.7)
set -u

PKG_DIR=${1:-/packages}
REL=${OPENWRT_RELEASE:-21.02.7}
ARCH=x86_64
PKG_NAME=luci-app-lte-stick
FAIL=0
WARN=0

ok()   { printf 'ok   - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; FAIL=1; }
warn() { printf 'WARN - %s\n' "$1"; WARN=1; }

# mode_sym <octal> -> rwx symbol string (explicit lookup: this minimal
# rootfs' ash handles nested parameter expansions unreliably)
mode_sym() {
	case "$1" in
	755) printf 'rwxr-xr-x';;
	750) printf 'rwxr-x---';;
	700) printf 'rwx------';;
	644) printf 'rw-r--r--';;
	664) printf 'rw-rw-r--';;
	600) printf 'rw-------';;
	*)   printf '???';;
	esac
}

# check_mode <path> <expected-mode> [acceptable-mode...]
# NOTE: this minimal rootfs has no stat/awk/cut applets - derive the mode
# from the first field of "ls -ld" and compare rwx symbols.
check_mode() {
	_p=$1; _exp=$2; shift 2
	[ -e "$_p" ] || { fail "$_p missing"; return; }
	_lsout=$(ls -ld "$_p" 2>/dev/null) || { warn "cannot ls $_p"; return; }
	_got=${_lsout%% *}          # e.g. -rw-r--r--
	_got=${_got#?}              # strip file-type char
	for _a in "$_exp" "$@"; do
		if [ "$_got" = "$(mode_sym "$_a")" ]; then ok "$_p mode $_a"; return; fi
	done
	warn "$_p mode $_got (expected $_exp)"
}

check_file() {
	if [ -f "$1" ]; then ok "$1 present"; else fail "$1 missing"; fi
}

echo "== package manager detection =="
if command -v opkg >/dev/null 2>&1; then
	PM=opkg
	ok "opkg found ($(opkg --version 2>&1 | head -n1))"
elif command -v apk >/dev/null 2>&1; then
	PM=apk
	warn "apk found - .ipk artifacts cannot be installed by apk;"
	warn "an .apk build would be required for this branch (21.02 uses opkg)"
else
	fail "neither opkg nor apk found in container"
	exit 1
fi

# locate the artifact
IPK=$(ls "$PKG_DIR"/*.ipk 2>/dev/null | head -n1)
if [ -z "$IPK" ]; then
	fail "no .ipk found in $PKG_DIR"
	exit 1
fi
ok "artifact: $IPK"

if [ "$PM" = opkg ]; then
	echo "== repository setup =="
	mkdir -p /var/lock /tmp
	# The prebuilt rootfs image may point at stale feeds; pin to the
	# release repositories that match the SDK used for the build.
	cat > /etc/opkg/distfeeds.conf <<EOF
src/gz openwrt_core https://downloads.openwrt.org/releases/$REL/targets/x86/64/packages
src/gz openwrt_base https://downloads.openwrt.org/releases/$REL/packages/$ARCH/base
src/gz openwrt_luci https://downloads.openwrt.org/releases/$REL/packages/$ARCH/luci
src/gz openwrt_packages https://downloads.openwrt.org/releases/$REL/packages/$ARCH/packages
src/gz openwrt_routing https://downloads.openwrt.org/releases/$REL/packages/$ARCH/routing
EOF
	[ -f /etc/opkg.conf ] || printf 'dest root /\n' > /etc/opkg.conf
	# The minimal rootfs image ships no arch lines: without "arch all" every
	# Architecture: all package (our ipk and most luci deps) is ignored by
	# opkg ("has no valid architecture").
	grep -q '^arch all' /etc/opkg.conf || echo 'arch all 1' >> /etc/opkg.conf
	grep -q '^arch x86_64' /etc/opkg.conf || echo 'arch x86_64 10' >> /etc/opkg.conf

	echo "== opkg update =="
	if ! opkg update; then
		warn "https update failed, retrying over http"
		sed -i 's|https://|http://|' /etc/opkg/distfeeds.conf
		opkg update || { fail "opkg update failed"; exit 1; }
	fi
	ok "package lists updated"

	echo "== install =="
	opkg install "$IPK" || { fail "opkg install failed"; exit 1; }
	ok "opkg install succeeded (incl. dependencies)"

	if opkg list-installed | grep -q "^$PKG_NAME - "; then
		ok "$PKG_NAME listed in opkg list-installed"
	else
		fail "$PKG_NAME not listed in opkg list-installed"
	fi
elif [ "$PM" = apk ]; then
	echo "== install (apk) =="
	case "$IPK" in
	*.apk) apk add --allow-untrusted "$IPK" || { fail "apk add failed"; exit 1; } ;;
	*) fail "apk present but artifact is .ipk - cannot install"; exit 1 ;;
	esac
fi

echo "== installed files and permissions =="
# scripts that must be executable
check_mode /usr/libexec/lte-stick-exec 755
check_mode /etc/uci-defaults/99-lte-stick 755
# secret config must be owner-only
check_mode /etc/config/lte-stick 600
# data files; 664 is tolerated with a warning (repo keeps group-write bit,
# build scripts do not normalize it)
check_file /usr/lib/lua/luci/controller/lte_stick.lua
check_mode /usr/lib/lua/luci/controller/lte_stick.lua 644 664
check_file /usr/lib/lua/luci/model/cbi/lte_stick.lua
check_mode /usr/lib/lua/luci/model/cbi/lte_stick.lua 644 664
check_file /usr/lib/lua/luci/lte_stick/api.lua
check_mode /usr/lib/lua/luci/lte_stick/api.lua 644 664
check_file /usr/lib/lua/luci/view/lte_stick/status.htm
check_mode /usr/lib/lua/luci/view/lte_stick/status.htm 644 664
check_file /usr/share/luci/menu.d/lte-stick.json
check_mode /usr/share/luci/menu.d/lte-stick.json 644 664

echo "== lua interpreter =="
LUA=$(command -v lua || command -v lua5.1 || true)
LUAC=$(command -v luac || command -v luac5.1 || true)
if [ -n "$LUA" ]; then ok "interpreter: $LUA ($($LUA -v 2>&1))"; else fail "no lua interpreter installed"; fi
if [ -n "$LUAC" ]; then ok "compiler: $LUAC"; else warn "no luac - falling back to loadfile() syntax check"; fi

lua_files="
/usr/lib/lua/luci/controller/lte_stick.lua
/usr/lib/lua/luci/model/cbi/lte_stick.lua
/usr/lib/lua/luci/lte_stick/api.lua
"

echo "== lua syntax check =="
for f in $lua_files; do
	[ -f "$f" ] || { fail "$f missing (syntax)"; continue; }
	if [ -n "$LUAC" ]; then
		# shellcheck disable=SC2086
		$LUAC -p "$f" && ok "syntax ok: $f" || fail "syntax error: $f"
	elif [ -n "$LUA" ]; then
		# shellcheck disable=SC2086
		$LUA -e "assert(loadfile('$f'))" >/dev/null 2>&1 \
			&& ok "syntax ok: $f" || fail "syntax error: $f"
	fi
done

echo "== lua require test (real luci environment) =="
# LuCI modules live in /usr/lib/lua/luci; dependencies (luci-base,
# luci-lib-jsonc) were pulled in by opkg install above.
export LUA_PATH="/usr/lib/lua/?.lua;/usr/lib/lua/?/init.lua;;"
if [ -n "$LUA" ]; then
	for m in luci.jsonc luci.http luci.model.uci \
	         luci.controller.lte_stick luci.lte_stick.api; do
		if $LUA -e "require '$m'" >/dev/null 2>&1; then
			ok "require $m"
		else
			fail "require $m failed:"
			$LUA -e "require '$m'" 2>&1 | sed 's/^/       /'
		fi
	done
	# NOTE: luci.model.cbi.lte_stick is deliberately NOT required: the CBI
	# file executes top-level code (Map()/TypedSection globals) that only
	# exists inside the LuCI request pipeline. It is covered by the syntax
	# check above; the modules it needs (luci.model.uci, luci.http) are
	# verified via the require loop.
fi

echo "== menu.d json valid (parsed with luci.jsonc) =="
if [ -n "$LUA" ]; then
	$LUA -e 'local j=require "luci.jsonc"; local f=assert(io.open("/usr/share/luci/menu.d/lte-stick.json")); local t=j.parse(f:read "*a"); assert(type(t)=="table"); assert(t["admin/services/lte_stick"])' >/dev/null 2>&1 \
		&& ok "menu.d/lte-stick.json parses and has admin/services/lte_stick" \
		|| fail "menu.d/lte-stick.json invalid or missing expected key"
fi

echo "== shell script syntax =="
for f in /usr/libexec/lte-stick-exec /etc/uci-defaults/99-lte-stick; do
	if [ -f "$f" ]; then
		sh -n "$f" && ok "sh -n ok: $f" || fail "sh -n error: $f"
	fi
done

echo "== collectd exec script smoke run =="
if [ -x /usr/libexec/lte-stick-exec ]; then
	# No stick reachable in the container: the script must stay silent
	# and exit 0 (same contract as tests/run-tests.sh error cases).
	# NOTE: this rootfs has no timeout applet - guard its use.
	if command -v timeout >/dev/null 2>&1; then
		OUT=$(timeout 90 /usr/libexec/lte-stick-exec 2>&1)
	else
		OUT=$(/usr/libexec/lte-stick-exec 2>&1)
	fi
	RC=$?
	if [ $RC -eq 0 ]; then
		ok "lte-stick-exec exits 0 (silent without stick, output: '${OUT}')"
	else
		fail "lte-stick-exec exit code $RC (output: $OUT)"
	fi
else
	fail "/usr/libexec/lte-stick-exec not executable"
fi

echo "== uninstall =="
if [ "$PM" = opkg ]; then
	# Simulate a user modification (uci would do the same in real life):
	# opkg deletes UNmodified conffiles on remove but keeps changed ones.
	echo "# modified by install test" >> /etc/config/lte-stick
	opkg list-changed-conffiles 2>/dev/null | grep -q 'lte-stick' \
		&& ok "opkg list-changed-conffiles detects the modification" \
		|| warn "modification not listed by opkg list-changed-conffiles"
	opkg remove "$PKG_NAME" || fail "opkg remove failed"
	# Code files must be gone after removal ...
	for f in \
		/usr/lib/lua/luci/controller/lte_stick.lua \
		/usr/lib/lua/luci/model/cbi/lte_stick.lua \
		/usr/lib/lua/luci/lte_stick/api.lua \
		/usr/lib/lua/luci/view/lte_stick/status.htm \
		/usr/libexec/lte-stick-exec \
		/usr/share/luci/menu.d/lte-stick.json \
		/etc/uci-defaults/99-lte-stick; do
		[ -e "$f" ] && fail "$f still present after removal" || ok "$f removed"
	done
	# ... but the modified uci config is a conffile and must be kept.
	# NOTE: opkg (unlike dpkg) has NO purge sub-command - a modified
	# conffile intentionally survives removal; that is the expected
	# end state on OpenWrt ("Not deleting modified conffile ...").
	if [ -f /etc/config/lte-stick ]; then
		ok "/etc/config/lte-stick kept (modified conffile - expected opkg behaviour)"
	else
		warn "/etc/config/lte-stick removed with the package (expected it to survive as modified conffile)"
	fi
	opkg list-installed | grep -q "^$PKG_NAME - " \
		&& fail "$PKG_NAME still listed after removal" \
		|| ok "$PKG_NAME no longer installed"
elif [ "$PM" = apk ]; then
	apk del "$PKG_NAME" || fail "apk del failed"
fi

echo "== opkg feed install test (local httpd + custom feed) =="
# Serve the package directory over HTTP, point opkg at it as a custom
# feed and install the package BY NAME - this proves the generated
# Packages index parses and name resolution works, i.e. exactly the
# mechanism the published GitHub Pages feed uses.
# The minimal rootfs may lack the httpd applet -> warn + skip (the
# host-side structural check in test_install.sh still covers the index).
have_httpd() {
	command -v httpd >/dev/null 2>&1 && return 0
	busybox --list 2>/dev/null | grep -qx httpd && return 0
	busybox 2>/dev/null | tr ',' '\n' | grep -qw httpd && return 0
	return 1
}
if [ "$PM" = opkg ] && [ -f "$PKG_DIR/Packages.gz" ]; then
	if have_httpd; then
		FEED_PORT=8099
		if command -v httpd >/dev/null 2>&1; then
			httpd -p "$FEED_PORT" -h "$PKG_DIR" -f &
		else
			busybox httpd -p "$FEED_PORT" -h "$PKG_DIR" -f &
		fi
		HTTPD_PID=$!
		# give the server a moment (busybox sleep may only take integers)
		sleep 2 2>/dev/null || sleep 1
		# isolate our feed: dependencies are already installed from the
		# phases above, so move the official feeds aside for this test
		mv /etc/opkg/distfeeds.conf /etc/opkg/distfeeds.conf.feedtest 2>/dev/null
		printf 'src/gz %s-feed http://127.0.0.1:%s\n' "$PKG_NAME" "$FEED_PORT" \
			> /etc/opkg/customfeeds.conf
		if opkg update; then
			ok "opkg update against local feed (Packages.gz served by busybox httpd)"
			if opkg install "$PKG_NAME"; then
				ok "opkg install $PKG_NAME by name (resolved via feed index)"
				check_file /usr/lib/lua/luci/controller/lte_stick.lua
				check_file /usr/libexec/lte-stick-exec
				opkg remove "$PKG_NAME" >/dev/null 2>&1 \
					&& ok "feed-installed package removed again" \
					|| warn "could not remove feed-installed package"
			else
				fail "opkg install by name from local feed failed"
			fi
		else
			fail "opkg update against local feed failed"
		fi
		mv /etc/opkg/distfeeds.conf.feedtest /etc/opkg/distfeeds.conf 2>/dev/null
		kill "$HTTPD_PID" 2>/dev/null
	else
		warn "no httpd applet in this rootfs - feed install test skipped"
	fi
else
	warn "feed install test skipped (opkg missing Packages.gz in $PKG_DIR?)"
fi

echo
if [ $FAIL -eq 0 ]; then
	if [ $WARN -eq 0 ]; then
		echo "ALL CONTAINER TESTS PASSED"
	else
		echo "CONTAINER TESTS PASSED (with warnings)"
	fi
	exit 0
else
	echo "CONTAINER TESTS FAILED"
	exit 1
fi