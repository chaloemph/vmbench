#!/usr/bin/env bash
# Tests for `vmbench setup tools` (lib/tools.sh) and the hint of `vmbench run` when tools are missing. PATH holds only
# basic utilities plus stub sudo, apt-get, dpkg and id, so every benchmark tool is "missing" and the stub apt-get
# "installs" a package by creating its commands. Needs no network, no sudo, no apt. Usage: bash tests/test_setup_tools.sh
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
ROOT=$PWD
VM=$ROOT/vmbench
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
check() { # name, ok (0 = pass), details...
  local name=$1 ok=$2; shift 2
  if [ "$ok" = 0 ]; then pass=$((pass + 1)); printf 'ok   %s\n' "$name"
  else fail=$((fail + 1)); printf 'FAIL %s\n' "$name"; [ $# -gt 0 ] && printf '       %s\n' "$@"; fi
}

# --- the basic utilities, nothing else (no benchmark tool, no sudo, no apt-get)
MIN=$TMP/minbin; mkdir -p "$MIN"
for t in bash env sed awk grep sort cat dirname basename readlink mktemp date tr head tail cut wc uname ls df \
         timeout nproc hostname id rm mkdir chmod touch sleep setsid; do
  p=$(type -P "$t") && ln -s "$p" "$MIN/$t"
done

# --- stubs. LOG gets one line per sudo and apt-get call; INST is where apt-get puts the commands it "installs"
FAKE=$TMP/fake; mkdir -p "$FAKE"
cat > "$FAKE/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$LOG"
case $1 in
  -n) [ "${SUDO_NOPASS:-0}" = 1 ]; exit ;;
  -v) exit 0 ;;
esac
exec "$@"
EOF
cat > "$FAKE/apt-get" <<'EOF'
#!/usr/bin/env bash
echo "apt-get $*" >> "$LOG"
while [ $# -gt 0 ] && [ "$1" != install ]; do shift; done
[ $# -gt 0 ] || exit 0          # update
shift; [ "${1:-}" = -y ] && shift
for p; do case " ${APT_FAIL_PKG:-} " in *" $p "*) echo "E: Unable to locate package $p" >&2; exit 100 ;; esac; done
for p; do
  case " ${APT_NOOP_PKG:-} " in *" $p "*) continue ;; esac
  case $p in
    7zip) if [ "${APT_7ZZ_ONLY:-0}" = 1 ]; then c=7zz; else c=7z; fi ;;
    p7zip-full) c=7z ;;
    sysstat) c=mpstat ;;
    postgresql-contrib) c=pgbench ;;
    coreutils) c=sha256sum ;;
    lmbench) touch "$INST/.lmbench"; continue ;;
    python3-openpyxl) touch "$INST/.openpyxl"; continue ;;
    python3) printf '#!/bin/sh\ncase "$*" in *"import openpyxl"*) [ -e "$INST/.openpyxl" ]; exit ;; esac\nexit 0\n' > "$INST/python3"; chmod +x "$INST/python3"; continue ;;
    postgresql) printf '#!/bin/sh\nexit ${PSQL_RC:-0}\n' > "$INST/psql"; chmod +x "$INST/psql"; continue ;;
    *) c=$p ;;
  esac
  printf '#!/bin/sh\nexit 0\n' > "$INST/$c"; chmod +x "$INST/$c"
done
EOF
cat > "$FAKE/dpkg" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-L lmbench" ] && [ -e "$INST/.lmbench" ] && echo /usr/lib/lmbench/bin/x86_64-linux-gnu/lat_mem_rd
EOF
chmod +x "$FAKE"/*
NOAPT=$TMP/noapt; mkdir -p "$NOAPT"; ln -s "$FAKE/sudo" "$NOAPT/sudo"; ln -s "$FAKE/dpkg" "$NOAPT/dpkg"
NOSUDO=$TMP/nosudo; mkdir -p "$NOSUDO"; ln -s "$FAKE/apt-get" "$NOSUDO/apt-get"; ln -s "$FAKE/dpkg" "$NOSUDO/dpkg"
ROOTID=$TMP/rootid; mkdir -p "$ROOTID"; printf '#!/bin/sh\necho 0\n' > "$ROOTID/id"; chmod +x "$ROOTID/id"

export HOME=$TMP/home DATA_DIR=$TMP/data CB=$TMP/no-cpubench LOG=$TMP/log INST=$TMP/inst
unset STAGES QUICK RAW_DEV PEER STREAM_C STREAM_SKIP_CHECK
mkdir -p "$HOME"
BASH_BIN=$(command -v bash)

# t [STUBDIR] -- ARGS...: vmbench with a fresh install folder and log; OUT (stdout+stderr), RC
t() {
  local stubs=$FAKE
  if [ "$1" != -- ]; then stubs=$1; shift; fi
  shift
  [ "${KEEP_INST:-0}" = 1 ] || { rm -rf "$INST"; mkdir -p "$INST"; }; : > "$LOG"
  OUT=$(PATH="$INST:$stubs:$MIN" timeout 60 "$BASH_BIN" "$VM" "$@" 2>&1); RC=$?
}
logged() { grep -qF -- "$1" "$LOG"; }
DEFAULT_PKGS="sysbench 7zip openssl jq gcc lmbench curl coreutils fio python3 python3-openpyxl sysstat tmux numactl"

# --- --print and the stage selection
t -- setup tools --print
[ "$RC" = 0 ] && [[ $OUT == *"sudo apt-get install -y $DEFAULT_PKGS"* ]] && [ ! -s "$LOG" ] \
  && check "--print: the packages of cpu, mem and disk plus python3, openpyxl, sysstat, tmux, numactl; no sudo, no apt-get" 0 \
  || check "--print: the packages of cpu, mem and disk plus python3, openpyxl, sysstat, tmux, numactl; no sudo, no apt-get" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"
[[ $OUT == *"missing for the stages cpu mem disk: sysbench 7z openssl jq gcc lmbench curl sha256sum fio python3 openpyxl mpstat tmux numactl"* ]] \
  && check "--print names the missing commands, each once" 0 || check "--print names the missing commands, each once" 1 "$OUT"

t -- setup tools --only disk --print
[ "$RC" = 0 ] && [[ $OUT == *"sudo apt-get install -y fio jq python3 python3-openpyxl sysstat tmux"* ]] \
  && check "--only disk: fio and jq, no numactl without mem" 0 || check "--only disk: fio and jq, no numactl without mem" 1 "rc=$RC" "$OUT"

t -- setup tools --only=sustain --print
[ "$RC" = 0 ] && [[ $OUT == *"sudo apt-get install -y stress-ng python3 python3-openpyxl sysstat tmux"* ]] \
  && check "--only=LIST form" 0 || check "--only=LIST form" 1 "rc=$RC" "$OUT"

t -- setup tools --with pg --print
[ "$RC" = 0 ] && [[ $OUT == *" fio postgresql-contrib postgresql python3 python3-openpyxl sysstat"* ]] \
  && check "--with pg adds postgresql-contrib (pgbench) and postgresql (psql) to the defaults" 0 \
  || check "--with pg adds postgresql-contrib (pgbench) and postgresql (psql) to the defaults" 1 "rc=$RC" "$OUT"

STAGES=disk t -- setup tools --print
[ "$RC" = 0 ] && [[ $OUT == *"sudo apt-get install -y fio jq python3 python3-openpyxl sysstat tmux"* ]] \
  && check "STAGES selects the stages like vmbench run" 0 || check "STAGES selects the stages like vmbench run" 1 "rc=$RC" "$OUT"

# --- usage errors: exit 2, nothing called
t -- setup tools --only foo
[ "$RC" = 2 ] && [[ $OUT == *"unknown stage 'foo'"* ]] && [ ! -s "$LOG" ] && check "unknown stage: exit 2" 0 || check "unknown stage: exit 2" 1 "rc=$RC" "$OUT"
t -- setup tools --bogus
[ "$RC" = 2 ] && [[ $OUT == *"unknown option '--bogus'"* ]] && check "unknown option: exit 2" 0 || check "unknown option: exit 2" 1 "rc=$RC" "$OUT"
t -- setup tools --with web --only disk
[ "$RC" = 2 ] && [[ $OUT == *"not both"* ]] && check "--with and --only together: exit 2" 0 || check "--with and --only together: exit 2" 1 "rc=$RC" "$OUT"
t -- setup tools --only
[ "$RC" = 2 ] && [[ $OUT == *"--only needs a value"* ]] && check "--only without a value: exit 2" 0 || check "--only without a value: exit 2" 1 "rc=$RC" "$OUT"
t -- setup tools --help
[ "$RC" = 0 ] && [[ $OUT == *"vmbench setup tools --only disk"* ]] && check "--help" 0 || check "--help" 1 "rc=$RC" "$OUT"

# --- the install
SUDO_NOPASS=1 t -- setup tools
[ "$RC" = 0 ] && [[ $OUT == *"[ok] installed: $DEFAULT_PKGS"* ]] \
  && logged "sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get -o DPkg::Lock::Timeout=300 update -qq" \
  && logged "apt-get -o DPkg::Lock::Timeout=300 install -y $DEFAULT_PKGS" \
  && check "install: password-free sudo, no dialogs, waits for the dpkg lock, then every tool is there" 0 \
  || check "install: password-free sudo, no dialogs, waits for the dpkg lock, then every tool is there" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

SUDO_NOPASS=1 APT_7ZZ_ONLY=1 t -- setup tools --only cpu
[ "$RC" = 0 ] && logged "install -y p7zip-full" && [ "$(grep -c '^apt-get .* update' "$LOG")" = 1 ] && [[ $OUT == *"[ok] installed: sysbench 7zip openssl jq python3 python3-openpyxl sysstat tmux curl p7zip-full"* ]] \
  && check "7zip with only 7zz (Ubuntu 22.04, Debian 12): p7zip-full is added, apt-get update runs once" 0 \
  || check "7zip with only 7zz (Ubuntu 22.04, Debian 12): p7zip-full is added, apt-get update runs once" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

SUDO_NOPASS=1 APT_FAIL_PKG=7zip t -- setup tools --only cpu
[ "$RC" = 0 ] && [[ $OUT == *"trying one package at a time"* ]] && logged "install -y 7zip" && logged "install -y p7zip-full" \
  && [[ $OUT == *"[ok] installed: sysbench p7zip-full openssl jq python3 python3-openpyxl sysstat tmux curl"* ]] \
  && check "no 7zip package (Ubuntu 20.04): one by one, p7zip-full in its place" 0 \
  || check "no 7zip package (Ubuntu 20.04): one by one, p7zip-full in its place" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

SUDO_NOPASS=1 APT_FAIL_PKG=fio t -- setup tools --only disk
[ "$RC" = 1 ] && [[ $OUT == *"could not install: fio."* ]] && [[ $OUT == *"add-apt-repository universe"* ]] \
  && [[ $OUT == *"still missing after the install: fio"* ]] && [ -x "$INST/jq" ] && [ -x "$INST/tmux" ] \
  && check "one package that cannot be installed: the others are installed, it is named, exit 1 with the universe hint" 0 \
  || check "one package that cannot be installed: the others are installed, it is named, exit 1 with the universe hint" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

SUDO_NOPASS=1 APT_NOOP_PKG=fio t -- setup tools --only disk
[ "$RC" = 1 ] && [[ $OUT == *"still missing after the install: fio"* ]] \
  && check "a tool still missing after the install: exit 1, named" 0 || check "a tool still missing after the install: exit 1, named" 1 "rc=$RC" "$OUT"

# --- the extras that are not in the stage checks
t -- setup tools --only cpu --print
[[ $OUT == *"sudo apt-get install -y sysbench 7zip openssl jq python3 python3-openpyxl sysstat tmux curl"* ]] \
  && check "cpu adds curl (setup cpubench downloads with it)" 0 || check "cpu adds curl (setup cpubench downloads with it)" 1 "$OUT"
NOTIFY=1 t -- setup tools --only sustain --print
[[ $OUT == *"sudo apt-get install -y stress-ng python3 python3-openpyxl sysstat tmux curl jq"* ]] \
  && check "NOTIFY=1 adds curl and jq" 0 || check "NOTIFY=1 adds curl and jq" 1 "$OUT"
# have INST [MARKERS]: these commands are installed (the stub python3 has no openpyxl unless .openpyxl is there)
have() { rm -rf "$INST"; mkdir -p "$INST"; for c in $1; do printf '#!/bin/sh\nexit 0\n' > "$INST/$c"; chmod +x "$INST/$c"; done
         printf '#!/bin/sh\ncase "$*" in *"import openpyxl"*) [ -e "$INST/.openpyxl" ]; exit ;; esac\nexit 0\n' > "$INST/python3"
         chmod +x "$INST/python3"; for m in ${2:-}; do touch "$INST/$m"; done; }
have "fio jq mpstat tmux"; KEEP_INST=1 t -- setup tools --only disk --print
[[ $OUT == *"missing for the stages disk: openpyxl"* ]] && [[ $OUT == *"sudo apt-get install -y python3-openpyxl"* ]] \
  && check "python3 without openpyxl: only python3-openpyxl (the import is checked with python3 -I)" 0 \
  || check "python3 without openpyxl: only python3-openpyxl (the import is checked with python3 -I)" 1 "$OUT"

# --- nothing missing, and the next steps
have "sysbench 7z openssl jq gcc curl sha256sum fio mpstat tmux numactl" ".lmbench .openpyxl"; KEEP_INST=1 t -- setup tools
[ "$RC" = 0 ] && [[ $OUT == *"[ok] every tool of the stages cpu mem disk is installed"* ]] && [ ! -s "$LOG" ] \
  && [[ $OUT == *"next: vmbench setup cpubench"* ]] && [[ $OUT == *"check: vmbench list"* ]] \
  && check "nothing missing: [ok], no sudo, no apt-get, and the next step (setup cpubench)" 0 \
  || check "nothing missing: [ok], no sudo, no apt-get, and the next step (setup cpubench)" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"
mkdir -p "$TMP/cb"; printf '#!/bin/sh\n' > "$TMP/cb/cpubench"; chmod +x "$TMP/cb/cpubench"
CB=$TMP/cb SUDO_NOPASS=1 t -- setup tools --only cpu
[ "$RC" = 0 ] && [[ $OUT != *"setup cpubench"* ]] && check "cpubench already there: no setup cpubench step" 0 || check "cpubench already there: no setup cpubench step" 1 "rc=$RC" "$OUT"
PSQL_RC=2 SUDO_NOPASS=1 t -- setup tools --only pg
[ "$RC" = 0 ] && [[ $OUT == *"next: vmbench setup postgres"* ]] && check "pg with no database yet: next step setup postgres" 0 || check "pg with no database yet: next step setup postgres" 1 "rc=$RC" "$OUT"
SUDO_NOPASS=1 t -- setup tools --only pg
[ "$RC" = 0 ] && [[ $OUT != *"setup postgres"* ]] && check "pg database reachable: no setup postgres step" 0 || check "pg database reachable: no setup postgres step" 1 "rc=$RC" "$OUT"

# --- where it cannot install
t "$NOAPT" -- setup tools --only disk
[ "$RC" = 1 ] && [[ $OUT == *"no apt-get"* ]] && [ ! -s "$LOG" ] && check "no apt-get (Fedora, Alpine): exit 1 with the list" 0 || check "no apt-get (Fedora, Alpine): exit 1 with the list" 1 "rc=$RC" "$OUT"
t "$NOAPT" -- setup tools --only disk --print
[ "$RC" = 0 ] && [[ $OUT == *"fio jq"* ]] && check "no apt-get with --print: exit 0" 0 || check "no apt-get with --print: exit 0" 1 "rc=$RC" "$OUT"

t "$NOSUDO" -- setup tools --only disk
[ "$RC" = 1 ] && [[ $OUT == *"sudo is not installed"* ]] && ! logged "apt-get" \
  && check "not root and no sudo: exit 1, apt-get not called" 0 || check "not root and no sudo: exit 1, apt-get not called" 1 "rc=$RC" "$OUT"

rm -rf "$INST"; mkdir -p "$INST"; : > "$LOG"
OUT=$(PATH="$INST:$FAKE:$MIN" setsid -w "$BASH_BIN" "$VM" setup tools --only disk </dev/null 2>&1); RC=$?
[ "$RC" = 1 ] && [[ $OUT == *"no terminal to ask for the password"* ]] && ! logged "apt-get" \
  && check "sudo needs a password and there is no terminal (cron, CI): exit 1 at once, apt-get not called" 0 \
  || check "sudo needs a password and there is no terminal (cron, CI): exit 1 at once, apt-get not called" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

t "$ROOTID:$NOSUDO" -- setup tools --only disk
[ "$RC" = 0 ] && logged "apt-get -o DPkg::Lock::Timeout=300 install -y fio jq python3 python3-openpyxl sysstat tmux" && ! grep -q '^sudo' "$LOG" \
  && check "as root: apt-get without sudo" 0 || check "as root: apt-get without sudo" 1 "rc=$RC" "$OUT" "$(cat "$LOG")"

# --- vmbench run points to setup tools when a tool is missing; the help texts name it
t -- run --only disk
[ "$RC" = 2 ] && [[ $OUT == *"not ready: disk: fio is not installed"* ]] && [[ $OUT == *"hint: vmbench setup tools --only disk installs"* ]] \
  && check "run with a missing tool: the hint names setup tools with the same stages" 0 \
  || check "run with a missing tool: the hint names setup tools with the same stages" 1 "rc=$RC" "$OUT"
t -- run
[[ $OUT == *"hint: vmbench setup tools installs"* ]] && check "run of the default stages: the hint has no --only" 0 || check "run of the default stages: the hint has no --only" 1 "$OUT"
t -- run --only info,disk --quick
[[ $OUT == *"hint: vmbench setup tools --only info,disk installs"* ]] && check "--quick is accepted by run" 0 || check "--quick is accepted by run" 1 "$OUT"
t -- help
[[ $OUT == *"vmbench setup tools"* ]] && check "vmbench help lists setup tools" 0 || check "vmbench help lists setup tools" 1 "$OUT"
t -- setup bogus
[ "$RC" = 2 ] && [[ $OUT == *"cpubench, postgres or tools"* ]] && check "unknown setup target names tools" 0 || check "unknown setup target names tools" 1 "rc=$RC" "$OUT"
t -- run --help
[[ $OUT == *"--quick "* ]] && check "run --help lists --quick" 0 || check "run --help lists --quick" 1 "$OUT"

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
