#!/usr/bin/env bash
# Tests for the net stage with stub iperf3, sockperf and getent: which address sockperf gets for a host name, and the
# FAIL reasons. No network and no benchmark tool is needed (jq is). Usage: bash tests/test_net.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
ROOT=$PWD
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
check() { # name, ok (0 = pass), details...
  local name=$1 ok=$2; shift 2
  if [ "$ok" = 0 ]; then pass=$((pass + 1)); printf 'ok   %s\n' "$name"
  else fail=$((fail + 1)); printf 'FAIL %s\n' "$name"; [ $# -gt 0 ] && printf '       %s\n' "$@"; fi
}
if ! command -v jq >/dev/null 2>&1; then echo "skip net stage tests: jq is not installed"; exit 0; fi

mkdir -p "$TMP/stubs"
cat > "$TMP/stubs/iperf3" <<'STUB'
#!/usr/bin/env bash
echo "$2" >> "$CALLS/iperf3"
echo '{"end":{"sum_received":{"bits_per_second":10e9},"sum_received_bidir_reverse":{"bits_per_second":9e9},"sum":{"packets":1000000,"lost_percent":0.5}}}'
STUB
# like sockperf 3.7: a host name is an invalid address
cat > "$TMP/stubs/sockperf" <<'STUB'
#!/usr/bin/env bash
echo "$3" >> "$CALLS/sockperf"
[[ $3 =~ ^[0-9.]+$ ]] || { echo "sockperf: '-i' Invalid address: $3"; exit 1; }
[ -z "${NO_SERVER:-}" ] || { echo "sockperf: No messages were received from the server"; exit 1; }
echo "sockperf: ====> avg-latency=16.260 (std-dev=6.336)"
echo "sockperf: ---> percentile 99.000 =   40.500"
STUB
cat > "$TMP/stubs/getent" <<'STUB'
#!/usr/bin/env bash
[ "$1" = ahostsv4 ] || exit 1
case $2 in
  peer.test) printf '192.0.2.10      STREAM peer.test\n192.0.2.10      DGRAM  \n192.0.2.11      STREAM \n' ;;
  192.0.2.20) printf '192.0.2.20      STREAM 192.0.2.20\n' ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$TMP/stubs/"*

net_run() { # peer, env...: runs stage_net_run, prints results.tsv and status.tsv
  local peer=$1; shift
  rm -rf "$TMP/out"; mkdir -p "$TMP/out"
  env PATH="$TMP/stubs:$PATH" CALLS="$TMP/out" PEER="$peer" "$@" bash -c '
    set -uo pipefail
    VMBENCH_HOME=$1; OUT=$2
    for f in common metrics stages; do . "$VMBENCH_HOME/lib/$f.sh"; done
    . "$VMBENCH_HOME/stages/net.sh"
    RES=$OUT/results.tsv; STATUS=$OUT/status.tsv; : > "$STATUS"; : > "$RES"; NPROC=4; QUICK=1; LABEL=lbl
    stage_net_run > "$OUT/stage.out" 2>&1
    cat "$RES" "$STATUS"
  ' _ "$ROOT" "$TMP/out"
}
calls() { sort -u "$TMP/out/$1" 2>/dev/null | paste -sd' '; }

res=$(net_run peer.test)
[ "$(calls sockperf)" = 192.0.2.10 ] && check "a host name: sockperf gets its first IPv4 address" 0 || check "a host name: sockperf gets its first IPv4 address" 1 "got: $(calls sockperf)"
[ "$(calls iperf3)" = peer.test ] && check "a host name: iperf3 gets --peer unchanged" 0 || check "a host name: iperf3 gets --peer unchanged" 1 "got: $(calls iperf3)"
if grep -qP '^net\.sockperf\.pingpong\.avg\t.*\t16\.260\t' <<<"$res" && grep -qP '^net\.sockperf\.pingpong\.p99\t.*\t40\.500\t' <<<"$res" && grep -qP '^net\tsockperf\tOK' <<<"$res"; then
  check "a host name: the latency is recorded and the step is OK" 0
else check "a host name: the latency is recorded and the step is OK" 1 "$res"; fi

res=$(net_run 192.0.2.20)
[ "$(calls sockperf)" = 192.0.2.20 ] && grep -qP '^net\tsockperf\tOK' <<<"$res" && check "an address goes to sockperf as it is" 0 || check "an address goes to sockperf as it is" 1 "got: $(calls sockperf)" "$res"

res=$(net_run v6only.test)
grep -qP '^net\tsockperf\tFAIL .*no IPv4 address found for v6only\.test' <<<"$res" && check "a name without an IPv4 address: FAIL says so" 0 || check "a name without an IPv4 address: FAIL says so" 1 "$res"
grep -qP '^net\.sockperf\.' <<<"$res" && check "a name without an IPv4 address: no latency is recorded" 1 "$res" || check "a name without an IPv4 address: no latency is recorded" 0
grep -qP '^net\tiperf-tcp\tOK' <<<"$res" && check "a name without an IPv4 address: iperf3 still counts" 0 || check "a name without an IPv4 address: iperf3 still counts" 1 "$res"

res=$(net_run peer.test NO_SERVER=1)
grep -qP "^net\tsockperf\tFAIL .*is 'sockperf server' running on peer\.test" <<<"$res" && check "no sockperf server: FAIL asks about the server" 0 || check "no sockperf server: FAIL asks about the server" 1 "$res"

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
