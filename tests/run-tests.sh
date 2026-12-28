#!/bin/sh
# Test runner for luci-app-lte-stick.
#
# Runs the collectd exec script (root/usr/libexec/lte-stick-exec) against
# a mock ZTE goform server (tests/mock_stick.js) that reproduces the
# behaviour verified on real hardware, including the LD nonce header
# gating and the uppercase-SHA256 hash chain.
#
# Requirements: node, curl, sha256sum, standard POSIX sh.
#
# Usage: tests/run-tests.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
EXEC="$ROOT/root/usr/libexec/lte-stick-exec"
PASS="testpass"
FAIL=0
PORT=18080

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"; kill $(jobs -p) 2>/dev/null' EXIT

# stubs first on PATH: uci/ip/ping
PATH="$HERE/bin:$PATH"
export PATH

assert_eq() { # desc expected actual
	if [ "$2" = "$3" ]; then
		echo "ok   - $1"
	else
		echo "FAIL - $1"
		echo "       expected: [$2]"
		echo "       actual:   [$3]"
		FAIL=1
	fi
}

start_mock() { # scenario; result port in MOCK_PORT_USED
	# NOTE: no command substitution — the PORT counter must survive here
	PORT=$((PORT + 1))
	MOCK_PORT_USED=$PORT
	MOCK_PORT=$PORT MOCK_SCENARIO=$1 MOCK_PASSWORD=$PASS \
		MOCK_LOG=$TMP/log.$PORT \
		node "$HERE/mock_stick.js" >"$TMP/mock.$PORT.out" 2>&1 &
	i=0
	while [ $i -lt 50 ]; do
		curl -s -m 1 -o /dev/null \
			"http://127.0.0.1:$PORT/goform/goform_get_cmd_process?cmd=imei" \
			&& break
		i=$((i + 1))
		sleep 0.1
	done
}

# COLLECTD_HOSTNAME is set by the collectd exec plugin at runtime; pin
# it here so the emitted identifiers are deterministic. (Unset, the
# script falls back to `hostname`, which varies between environments.)
export COLLECTD_HOSTNAME=mockhost

# Expected gauges: mock stick reports lte_rsrp=-101 (fixtures/status.json),
# the ping stub reports avg 71.3 ms / 0% loss (tests/bin/ping).
GAUGES_OK='PUTVAL "mockhost/lte-stick/lte_rsrp_dbm" N:-101
PUTVAL "mockhost/lte-stick/lte_ping_avg_ms" N:71.3
PUTVAL "mockhost/lte-stick/lte_ping_loss_pct" N:0'

# count output lines that are NOT a well-formed PUTVAL gauge
# (identifier grammar: host/plugin[-instance]/type[-instance],
# values per collectd-exec(5))
count_bad_putval() {
	printf '%s\n' "$1" | grep -vcE \
		'^PUTVAL "[^/]+/lte-stick/lte_[a-z0-9_]+" N:-?[0-9]+(\.[0-9]+)?$'
}

echo "== case 1: happy path (explicit URL) =="
start_mock ok; P=$MOCK_PORT_USED
OUT=$(LTE_STICK_URL="http://127.0.0.1:$P" LTE_STICK_PASSWORD="$PASS" \
	LTE_STICK_PING_TARGET=8.8.8.8 sh "$EXEC")
RC=$?
assert_eq "exit code 0" "0" "$RC"
assert_eq "emits gauges (hash chain verified by mock)" "$GAUGES_OK" "$OUT"
assert_eq "identifier grammar (all lines valid PUTVAL)" "0" "$(count_bad_putval "$OUT")"

echo "== case 2: wrong password (hash chain mismatch -> silent) =="
start_mock ok; P=$MOCK_PORT_USED
OUT=$(LTE_STICK_URL="http://127.0.0.1:$P" LTE_STICK_PASSWORD="wrongpw" \
	LTE_STICK_PING_TARGET=8.8.8.8 sh "$EXEC")
RC=$?
assert_eq "exit code 0 (no crash)" "0" "$RC"
assert_eq "no output on auth failure" "" "$OUT"

echo "== case 3: device reports badPassword =="
start_mock badpw; P=$MOCK_PORT_USED
OUT=$(LTE_STICK_URL="http://127.0.0.1:$P" LTE_STICK_PASSWORD="$PASS" \
	LTE_STICK_PING_TARGET=8.8.8.8 sh "$EXEC")
RC=$?
assert_eq "exit code 0" "0" "$RC"
assert_eq "no output" "" "$OUT"

echo "== case 4: empty LD nonce (device quirk) =="
start_mock empty-nonce; P=$MOCK_PORT_USED
OUT=$(LTE_STICK_URL="http://127.0.0.1:$P" LTE_STICK_PASSWORD="$PASS" \
	LTE_STICK_PING_TARGET=8.8.8.8 sh "$EXEC")
RC=$?
assert_eq "exit code 0" "0" "$RC"
assert_eq "no output" "" "$OUT"

echo "== case 5: LD nonce gating (quirk documentation) =="
start_mock ok; P=$MOCK_PORT_USED
NOHDR=$(curl -s -m 2 "http://127.0.0.1:$P/goform/goform_get_cmd_process?cmd=LD")
XHR=$(curl -s -m 2 -H "X-Requested-With: XMLHttpRequest" \
	-H "Referer: http://127.0.0.1:$P/index.html" \
	"http://127.0.0.1:$P/goform/goform_get_cmd_process?cmd=LD")
assert_eq "LD empty without XHR headers" '{"LD":""}' "$NOHDR"
if printf '%s' "$XHR" | grep -q '"LD":"[0-9A-F]\{8\}'; then
	echo "ok   - LD non-empty with XHR headers"
else
	echo "FAIL - LD non-empty with XHR headers: [$XHR]"; FAIL=1
fi

echo "== case 6: auto-detection via default route =="
start_mock ok; P=$MOCK_PORT_USED
# http_proxy routes probes to the fake 192.0.2.1 gateway (from ip stub)
# to the mock server, simulating "the stick is the default route".
OUT=$(LTE_STICK_URL=auto LTE_STICK_PASSWORD="$PASS" \
	LTE_STICK_PING_TARGET=8.8.8.8 \
	http_proxy="http://127.0.0.1:$P" \
	sh "$EXEC")
RC=$?
assert_eq "exit code 0" "0" "$RC"
assert_eq "detects stick and emits gauges" "$GAUGES_OK" "$OUT"

echo
if [ $FAIL -eq 0 ]; then
	echo "ALL TESTS PASSED"
else
	echo "TESTS FAILED"
	exit 1
fi
