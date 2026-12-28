#!/bin/sh
# On-device test suite for luci-app-lte-stick - runs ON the router.
#
# Prerequisite: the package is installed on the device (the container
# pipeline tests how to install it; here you scp the .ipk over and
# "opkg install" it once):
#   scp out/luci-app-lte-stick_1.0.1-r1_all.ipk root@<router>:/tmp/
#   ssh root@<router> 'opkg install /tmp/luci-app-lte-stick_*.ipk'
#
# Usage (from the host):
#   ssh root@<router> 'sh -' < tests/test_on_device.sh
#
# The stick's goform password is read from UCI on the device - it must
# be configured beforehand, e.g.:
#   ssh root@<router> "uci set lte-stick.cfg.password='<stick-pw>' \
#     && uci commit lte-stick"
# (or LuCI -> Services -> LTE Stick -> Configuration)
#
# Optional env:
#   LUCI_PASSWORD  router's root password - enables the LuCI HTTP
#                  endpoint + page tests (section D); skipped if empty
#   LUCI_BASE      router base URL (default http://127.0.0.1)
#
# Sections:
#   A package install + files + modes + lua checks        (always)
#   B uci config sanity                                    (always)
#   C live stick test: lte-stick-exec + luci.lte_stick.api (needs stick pw)
#   D LuCI HTTP data endpoint + pages                      (needs LUCI_PASSWORD)
#   E negative test: unreachable stick -> silent exit 0    (always)
set -u

PKG_NAME=luci-app-lte-stick
LUCI_BASE=${LUCI_BASE:-http://127.0.0.1}
LUCI_PASSWORD=${LUCI_PASSWORD:-}
FAIL=0
WARN=0

ok()   { printf 'ok   - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; FAIL=1; }
warn() { printf 'WARN - %s\n' "$1"; WARN=1; }
info() { printf 'note - %s\n' "$1"; }

# mode_sym <octal> -> rwx symbol string (explicit lookup, busybox-safe)
mode_sym() {
	case "$1" in
	755) printf 'rwxr-xr-x';;
	644) printf 'rw-r--r--';;
	600) printf 'rw-------';;
	*)   printf '???';;
	esac
}

# check_mode <path> <expected-mode> [acceptable-mode...]
# (works with and without the stat applet)
check_mode() {
	_p=$1; _exp=$2; shift 2
	[ -e "$_p" ] || { fail "$_p missing"; return; }
	_lsout=$(ls -ld "$_p" 2>/dev/null) || { warn "cannot ls $_p"; return; }
	_got=${_lsout%% *}
	_got=${_got#?}
	for _a in "$_exp" "$@"; do
		[ "$_got" = "$(mode_sym "$_a")" ] && { ok "$_p mode $_a"; return; }
	done
	warn "$_p mode $_got (expected $_exp)"
}

check_file() {
	if [ -f "$1" ]; then ok "$1 present"; else fail "$1 missing"; fi
}

echo "== A. package install + files + modes + lua =="
if opkg status "$PKG_NAME" >/dev/null 2>&1; then
	ok "$PKG_NAME installed ($(opkg status "$PKG_NAME" 2>/dev/null | grep '^Version' | awk '{print $2}'))"
else
	fail "$PKG_NAME not installed (run: opkg install /tmp/$PKG_NAME_*.ipk)"
fi

check_mode /usr/libexec/lte-stick-exec 755
check_mode /etc/uci-defaults/99-lte-stick 755
check_mode /etc/config/lte-stick 600
check_file /usr/lib/lua/luci/controller/lte_stick.lua
check_mode /usr/lib/lua/luci/controller/lte_stick.lua 644
check_file /usr/lib/lua/luci/model/cbi/lte_stick.lua
check_mode /usr/lib/lua/luci/model/cbi/lte_stick.lua 644
check_file /usr/lib/lua/luci/lte_stick/api.lua
check_mode /usr/lib/lua/luci/lte_stick/api.lua 644
check_file /usr/lib/lua/luci/view/lte_stick/status.htm
check_mode /usr/lib/lua/luci/view/lte_stick/status.htm 644
check_file /usr/share/luci/menu.d/lte-stick.json
check_mode /usr/share/luci/menu.d/lte-stick.json 644

LUA=$(command -v lua || command -v lua5.1 || true)
if [ -n "$LUA" ]; then
	ok "interpreter: $LUA ($($LUA -v 2>&1))"
	export LUA_PATH="/usr/lib/lua/?.lua;/usr/lib/lua/?/init.lua;;"
	for f in \
		/usr/lib/lua/luci/controller/lte_stick.lua \
		/usr/lib/lua/luci/model/cbi/lte_stick.lua \
		/usr/lib/lua/luci/lte_stick/api.lua; do
		$LUA -e "assert(loadfile('$f'))" >/dev/null 2>&1 \
			&& ok "syntax ok: $f" || fail "syntax error: $f"
	done
	for m in luci.jsonc luci.http luci.model.uci \
	         luci.controller.lte_stick luci.lte_stick.api; do
		$LUA -e "require '$m'" >/dev/null 2>&1 \
			&& ok "require $m" || {
			fail "require $m failed:"
			$LUA -e "require '$m'" 2>&1 | sed 's/^/       /'
		}
	done
	$LUA -e 'local j=require "luci.jsonc"; local f=assert(io.open("/usr/share/luci/menu.d/lte-stick.json")); local t=j.parse(f:read "*a"); assert(type(t)=="table"); assert(t["admin/services/lte_stick"])' >/dev/null 2>&1 \
		&& ok "menu.d json valid (admin/services/lte_stick)" \
		|| fail "menu.d json invalid or missing expected key"
else
	fail "no lua interpreter installed (package dependency missing?)"
fi

for f in /usr/libexec/lte-stick-exec /etc/uci-defaults/99-lte-stick; do
	if [ -f "$f" ]; then
		sh -n "$f" && ok "sh -n ok: $f" || fail "sh -n error: $f"
	fi
done

echo "== B. uci config sanity =="
uci -q get lte-stick.cfg.enabled >/dev/null 2>&1 \
	|| fail "uci: lte-stick config not present (run: uci-defaults 99-lte-stick)"
CONF_ENABLED=$(uci -q get lte-stick.cfg.enabled)
CONF_URL=$(uci -q get lte-stick.cfg.url)
CONF_PW=$(uci -q get lte-stick.cfg.password)
CONF_PING=$(uci -q get lte-stick.cfg.ping_target)
[ "$CONF_ENABLED" = "1" ] \
	&& ok "uci enabled=1" \
	|| { [ -z "$CONF_ENABLED" ] && warn "uci enabled not set (default on)" \
	                               || fail "uci enabled=$CONF_ENABLED (app is switched off)"; }
case "$CONF_URL" in
	""|auto) ok "uci url=$CONF_URL (auto-detect)";;
	http://*) ok "uci url=$CONF_URL (fixed)";;
	*) fail "uci url=$CONF_URL (expected auto or http://<ip>)";;
esac
[ -n "$CONF_PING" ] && ok "uci ping_target=$CONF_PING" \
                    || warn "uci ping_target empty (will default to 8.8.8.8)"
if [ -n "$CONF_PW" ]; then
	ok "uci stick password is set"
else
	warn "uci stick password NOT set - section C will be skipped"
	warn "set it with: uci set lte-stick.cfg.password='<pw>' && uci commit lte-stick"
fi

echo "== C. live stick test =="
if [ -n "$CONF_PW" ]; then
	# 1) collectd exec script: PUTVAL lines on stdout, exit 0
	OUT=$(/usr/libexec/lte-stick-exec 2>&1)
	RC=$?
	[ $RC -eq 0 ] && ok "lte-stick-exec exit 0" || fail "lte-stick-exec exit $RC: $OUT"
	if [ -n "$OUT" ]; then
		# identifier grammar: host/plugin[-instance]/type[-instance] -
		# every output line must be a well-formed PUTVAL gauge
		NBAD=$(printf '%s\n' "$OUT" | grep -vcE \
			'^PUTVAL "[^/]+/lte-stick/lte_[a-z0-9_]+" N:-?[0-9]+(\.[0-9]+)?$')
		[ "$NBAD" = "0" ] \
			&& ok "lte-stick-exec emits well-formed PUTVAL lines" \
			|| fail "lte-stick-exec output not all PUTVAL: $OUT"
		RSRP_EXEC=$(printf '%s' "$OUT" | sed -n 's/.*lte-stick\/lte_rsrp_dbm" N:\(-[0-9][0-9]*\).*/\1/p')
		if [ -n "$RSRP_EXEC" ]; then
			# LTE RSRP is negative dBm; sane field range is roughly -140..-44
			[ "$RSRP_EXEC" -ge -140 ] && [ "$RSRP_EXEC" -le -40 ] \
				&& ok "rsrp gauge plausible: $RSRP_EXEC dBm" \
				|| warn "rsrp gauge out of plausibility range: $RSRP_EXEC dBm"
		else
			warn "no rsrp gauge in output (stick not in LTE mode?): $OUT"
		fi
		printf '%s\n' "$OUT" | grep -q 'lte-stick/lte_ping_avg_ms' \
			&& ok "ping gauge present" \
			|| warn "no ping gauge in output (stick not in LTE mode, or ping not permitted?): $OUT"
	else
		fail "lte-stick-exec silent (stick unreachable or login failed)"
	fi

	# 2) Lua API path (same data, different code path)
	API_OUT=$($LUA -e '
		local uci = require "luci.model.uci".cursor()
		local s
		uci:foreach("lte-stick", "lte_stick", function(sec) s = sec; return false end)
		s = s or {}
		local api = require "luci.lte_stick.api"
		local okk, d, e = api.status(s.url or "auto", s.password or "")
		if okk and d then
			io.write(string.format("API_OK rsrp=%s ppp=%s net=%s imei=%s fw=%s\n",
				tostring(d.rsrp), tostring(d.ppp_status),
				tostring(d.network_type), tostring(d.imei), tostring(d.firmware)))
		else
			io.write("API_FAIL " .. tostring(e) .. "\n")
		end' 2>&1)
	case "$API_OUT" in
	API_OK*)
		ok "luci.lte_stick.api.status ok: $(printf '%s' "$API_OUT" | sed 's/API_OK //')"
		RSRP_API=$(printf '%s' "$API_OUT" | sed -n 's/.*rsrp=\(-[0-9][0-9]*\).*/\1/p')
		if [ -n "$RSRP_API" ] && [ -n "${RSRP_EXEC:-}" ]; then
			DIFF=$(( RSRP_API - RSRP_EXEC ))
			[ $DIFF -lt 0 ] && DIFF=$(( -DIFF ))
			[ $DIFF -le 3 ] && ok "rsrp consistent (api=$RSRP_API exec=$RSRP_EXEC)" \
			                || warn "rsrp differs between api ($RSRP_API) and exec ($RSRP_EXEC) by $DIFF dB"
		fi
		;;
	*)
		fail "luci.lte_stick.api.status failed: $API_OUT"
		;;
	esac
else
	info "skipped (no stick password in uci)"
fi

echo "== D. LuCI HTTP endpoint + pages =="
if [ -n "$LUCI_PASSWORD" ]; then
	JAR=$(mktemp /tmp/luci-test-cookies.XXXXXX)
	HTTP_CODE=$(curl -s -m 10 -c "$JAR" -o /dev/null -w '%{http_code}' \
		--data "username=root&password=$LUCI_PASSWORD" \
		"$LUCI_BASE/cgi-bin/luci/auth" 2>/dev/null)
	case "$HTTP_CODE" in
	200|302) ok "luci auth accepted ($HTTP_CODE)";;
	*)
		fail "luci auth failed (code $HTTP_CODE - wrong LUCI_PASSWORD?)"
		info "section D aborted"
		;;
	esac

	if [ "$HTTP_CODE" = 200 ] || [ "$HTTP_CODE" = 302 ]; then
		DATA_CODE=$(curl -s -m 20 -b "$JAR" -o /tmp/lte-test-data.json -w '%{http_code}' \
			"$LUCI_BASE/luci/admin/services/lte_stick/data" 2>/dev/null)
		[ "$DATA_CODE" = 200 ] \
			&& ok "GET /luci/admin/services/lte_stick/data -> 200" \
			|| fail "GET data endpoint returned $DATA_CODE"
		if [ "$DATA_CODE" = 200 ]; then
			grep -q '"ts"' /tmp/lte-test-data.json \
				&& ok "data endpoint returns a status snapshot" \
				|| fail "data endpoint returned unexpected body: $(cat /tmp/lte-test-data.json 2>/dev/null)"
			if [ -n "$CONF_PW" ]; then
				grep -q '"stick"' /tmp/lte-test-data.json \
					&& ok "data endpoint contains live stick data" \
					|| fail "no stick data in endpoint (but password is set): $(cat /tmp/lte-test-data.json 2>/dev/null)"
			fi
		fi

		for page in status config; do
			PG_CODE=$(curl -s -m 20 -b "$JAR" -o /tmp/lte-test-page.html -w '%{http_code}' \
				"$LUCI_BASE/luci/admin/services/lte_stick/$page" 2>/dev/null)
			if [ "$PG_CODE" = 200 ] && grep -q 'LTE' /tmp/lte-test-page.html; then
				ok "GET /luci/admin/services/lte_stick/$page -> 200 (page rendered)"
			else
				fail "GET page $page returned $PG_CODE or rendered without content"
			fi
		done
	fi
	rm -f "$JAR" /tmp/lte-test-data.json /tmp/lte-test-page.html
else
	info "skipped (no LUCI_PASSWORD given)"
fi

echo "== E. negative test: unreachable stick =="
# Fixed bad URL + dummy password: the script must stay silent and exit 0
# (collectd contract - a missing stick must not produce errors).
NOUT=$(LTE_STICK_URL=http://127.0.0.1 LTE_STICK_PASSWORD=definitely-wrong \
	/usr/libexec/lte-stick-exec 2>&1)
NRC=$?
if [ $NRC -eq 0 ] && [ -z "$NOUT" ]; then
	ok "unreachable stick: silent exit 0 (contract holds)"
else
	fail "unreachable stick: exit $NRC, output: $NOUT"
fi

echo
if [ $FAIL -eq 0 ]; then
	[ $WARN -eq 0 ] && echo "ALL DEVICE TESTS PASSED" \
	                || echo "DEVICE TESTS PASSED (with warnings)"
	exit 0
else
	echo "DEVICE TESTS FAILED"
	exit 1
fi
