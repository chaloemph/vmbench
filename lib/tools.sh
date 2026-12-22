#!/usr/bin/env bash
# lib/tools.sh - `vmbench setup tools`: install the tools that the selected stages need, with apt. Sourced, never
# executed; needs lib/common.sh, lib/stages.sh (load_stages done), lib/preflight.sh and lib/run.sh (stage_list).
#
#   cmd_setup_tools [--with LIST | --only LIST] [--print]
#   exit codes: 0 done (also: nothing was missing, or --print), 1 the install failed or cannot run here, 2 usage
#
# The tools come from the pre-flight checks of the stages: every "<tool> is not installed" that stage_<name>_check
# adds to PROBLEMS. A stage that needs a new tool therefore needs nothing here, unless the apt package has another
# name (tool_package). Tools that the stages use when they are there, but do not require, are added by tools_extra.
# This is the only part of vmbench that uses sudo, and only when the user runs it.

setup_tools_usage() {
  cat <<'USAGE'
vmbench setup tools - install the tools of the stages you run (apt-get, asks for sudo once)

  vmbench setup tools                 # the default stages: cpu, mem, disk
  vmbench setup tools --with web,pg   # the default stages plus web and pg
  vmbench setup tools --only disk     # only these stages
  vmbench setup tools --print         # print the apt-get line, install nothing

Options:
  --with LIST   add stages to the default ones (comma separated)
  --only LIST   only these stages (cannot be combined with --with)
  --print       show what is missing and the apt-get command, change nothing (no sudo)
  -h, --help    show this text

It installs what the pre-flight of those stages finds missing, plus sysstat (mpstat: CPU steal), tmux (--detach)
and, for mem, numactl. Debian and Ubuntu only (apt-get); elsewhere it lists the tools to install by hand.
Without password-free sudo it asks for the password on the terminal; with no terminal (cron, CI) it stops
instead of waiting. Exit codes: 0 done or nothing missing, 1 the install failed or cannot run here, 2 usage.
USAGE
}

# tool_package TOOL: the apt package that provides TOOL (the same name when nothing else is known)
tool_package() {
  case $1 in
    7z) echo 7zip ;;
    pgbench) echo postgresql-contrib ;;
    psql) echo postgresql ;;
    mpstat) echo sysstat ;;
    sha256sum) echo coreutils ;;
    *) echo "$1" ;;
  esac
}

# tools_extra STAGE...: tools that are used when installed but not required by the pre-flight
tools_extra() {
  echo mpstat   # CPU steal during the run
  echo tmux     # --detach
  case " $* " in *" mem "*) echo numactl ;; esac   # the cross-NUMA STREAM run
  return 0
}

# tools_missing STAGE...: every missing tool once, in the order the stages ask for them
tools_missing() {
  local s p
  {
    for s; do
      check_stage "$s"
      for p in "${PROBLEMS[@]+"${PROBLEMS[@]}"}"; do
        [[ $p =~ ^([A-Za-z0-9._+-]+)\ is\ not\ installed($|\ ) ]] && printf '%s\n' "${BASH_REMATCH[1]}"
      done
    done
    for p in $(tools_extra "$@"); do need "$p" || printf '%s\n' "$p"; done
  } | awk '!seen[$0]++'
}

# tools_apt PACKAGE...: apt-get install, as root or through sudo. No dialogs (debconf, needrestart), and it waits up
# to 5 minutes for the dpkg lock, which unattended-upgrades often holds on a VM that has just started.
tools_apt() {
  local sudo=()
  if [ "$(id -u)" != 0 ]; then
    need sudo || { echo "sudo is not installed; as root run: apt-get install -y $*" >&2; return 1; }
    if ! sudo -n true 2>/dev/null; then
      # /dev/tty, not stdin: under `curl ... | bash` stdin is the pipe but sudo can still ask on the terminal
      if ! { : </dev/tty; } 2>/dev/null; then
        echo "no password-free sudo and no terminal to ask for the password; run: sudo apt-get install -y $*" >&2
        return 1
      fi
      sudo -v || { echo "sudo failed (is this user allowed to use sudo?)" >&2; return 1; }
    fi
    sudo=(sudo)
  fi
  local apt=(${sudo[@]+"${sudo[@]}"} env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get -o DPkg::Lock::Timeout=300)
  if [ -z "${TOOLS_APT_UPDATED:-}" ]; then
    "${apt[@]}" update -qq || { echo "apt-get update failed (no network, or a broken source in /etc/apt)" >&2; return 1; }
    TOOLS_APT_UPDATED=1
  fi
  "${apt[@]}" install -y "$@" && return 0
  echo "apt-get install failed. On Ubuntu sysbench, fio, lmbench, 7zip, iperf3 and sockperf are in 'universe':" \
       "sudo add-apt-repository universe" >&2
  return 1
}

cmd_setup_tools() {
  local opt val add="" only="" have_only="" print=0 selected t
  local tools=() pkgs=() left=()
  while [ $# -gt 0 ]; do
    opt=$1; val=""
    case $opt in --*=*) val=${opt#*=}; opt=${opt%%=*} ;; esac
    case $opt in
      --with|--only)
        if [ "$opt" = "$1" ]; then [ $# -ge 2 ] || die "$opt needs a value"; val=$2; shift; fi
        [ -n "$val" ] || die "$opt needs a value"
        if [ "$opt" = --with ]; then add="$add $(stage_list "$val")" || exit 2
        else only="$only $(stage_list "$val")" || exit 2; have_only=1; fi ;;
      --print) print=1 ;;
      -h|--help) setup_tools_usage; exit 0 ;;
      *) die "unknown option '$1' for setup tools (see: vmbench setup tools --help)" ;;
    esac
    shift
  done
  [ -z "$have_only" ] || [ -z "$add" ] || die "use --with or --only, not both"
  if [ -n "$have_only" ]; then selected=$only
  elif [ -n "$add" ]; then selected="$DEFAULT_STAGES $add"
  elif [ -n "${STAGES:-}" ]; then selected=$(stage_list "$STAGES") || exit 2
  else selected=$DEFAULT_STAGES
  fi
  # shellcheck disable=SC2086  # word splitting of the stage list is intended
  set -- $selected

  # the settings the stage checks read, with the defaults of `vmbench run`
  QUICK=${QUICK:-0} CB=${CB:-$HOME/cpubench-current} DATA_DIR=${DATA_DIR:-$HOME/bench-data}
  RAW_DEV=${RAW_DEV:-} PEER=${PEER:-} PGPORT=${PGPORT:-5433} PGDATABASE=${PGDATABASE:-bench}
  export PGPORT PGDATABASE

  mapfile -t tools < <(tools_missing "$@")
  if [ "${#tools[@]}" -eq 0 ]; then
    echo "[ok] every tool of the stages $* is installed"
    return 0
  fi
  for t in "${tools[@]}"; do pkgs+=("$(tool_package "$t")"); done
  mapfile -t pkgs < <(printf '%s\n' "${pkgs[@]}" | awk '!seen[$0]++')
  echo "missing for the stages $*: ${tools[*]}"

  if ! need apt-get; then
    echo "this machine has no apt-get: install them with its package manager (the names can differ," \
         "for example p7zip for 7z on Fedora), then check with: vmbench list" >&2
    [ "$print" = 1 ] && return 0
    return 1
  fi
  if [ "$print" = 1 ]; then
    echo "sudo apt-get install -y ${pkgs[*]}"
    return 0
  fi

  echo "installing: ${pkgs[*]}"
  if ! tools_apt "${pkgs[@]}"; then
    # Ubuntu 20.04 and Debian 11 have no 7zip package at all: try once more with p7zip-full in its place
    [[ " ${pkgs[*]} " == *" 7zip "* ]] && [ -n "${TOOLS_APT_UPDATED:-}" ] || return 1
    echo "retrying with p7zip-full instead of 7zip"
    for t in "${!pkgs[@]}"; do [ "${pkgs[$t]}" != 7zip ] || pkgs[t]=p7zip-full; done
    tools_apt "${pkgs[@]}" || return 1
  fi
  # Ubuntu 22.04 and Debian 12: the 7zip package has only 7zz, the cpu stage calls 7z
  if ! need 7z && [[ " ${pkgs[*]} " == *" 7zip "* ]]; then
    echo "7zip gave no 7z command here, adding p7zip-full"
    if tools_apt p7zip-full; then pkgs+=(p7zip-full); fi
  fi
  mapfile -t left < <(tools_missing "$@")
  if [ "${#left[@]}" -gt 0 ]; then
    echo "still missing after the install: ${left[*]}" >&2
    return 1
  fi
  echo "[ok] installed: ${pkgs[*]}"
}
