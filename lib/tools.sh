#!/usr/bin/env bash
# lib/tools.sh - `vmbench setup tools`: install the tools that the selected stages need, with apt. Sourced, never
# executed; needs lib/common.sh, lib/stages.sh (load_stages done), lib/preflight.sh and lib/run.sh (stage_list).
#
#   cmd_setup_tools [--with LIST | --only LIST] [--print] [--no-cpubench]
#   exit codes: 0 done (also: nothing was missing, or --print), 1 the install failed or cannot run here, 2 usage
#
# The tools come from the pre-flight checks of the stages: every "<tool> is not installed" that stage_<name>_check
# adds to PROBLEMS. A stage that needs a new tool therefore needs nothing here, unless the apt package has another
# name (tool_package). What the run and the reports use outside the stage checks is added by tools_extra.
# This is the only part of vmbench that uses sudo, and only when the user runs it. With cpu or web selected it then
# downloads cpubench as well (setup/cpubench.sh, as the user, never through sudo), unless --no-cpubench.

setup_tools_usage() {
  cat <<'USAGE'
vmbench setup tools - install the tools of the stages you run (apt-get, asks for sudo once)

  vmbench setup tools                 # the default stages: cpu, mem, disk
  vmbench setup tools --with web,pg   # the default stages plus web and pg
  vmbench setup tools --only disk     # only these stages
  vmbench setup tools --print         # print the apt-get line, install nothing
  vmbench setup tools --no-cpubench   # the packages only, no cpubench download

Options:
  --with LIST     add stages to the default ones (comma separated)
  --only LIST     only these stages (cannot be combined with --with)
  --print         show what is missing and the apt-get command, change nothing (no sudo)
  --no-cpubench   do not download cpubench (otherwise done for cpu and web when it is missing)
  -h, --help      show this text

It installs what the pre-flight of those stages finds missing, plus python3 and python3-openpyxl (the reports and
review.xlsx), sysstat (mpstat: CPU steal), tmux (--detach), curl and sha256sum for cpu and web (cpubench), numactl for mem,
and curl and jq when NOTIFY=1. With cpu or web selected it then downloads cpubench like `vmbench setup cpubench`
(no sudo; into ~/cpubench-<release>, or into CB when that is set; VERSION=<tag> pins a release). A package that
cannot be installed does not stop the others or cpubench: they are tried one by one, and it names the ones that
failed and the stages that can still run. Debian and Ubuntu only (apt-get); elsewhere it lists the tools to install by hand.
Without password-free sudo it asks for the password on the terminal; with no terminal (cron, CI) it stops instead
of waiting. Exit codes: 0 done or nothing missing, 1 the install failed or cannot run here, 2 usage.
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
    openpyxl) echo python3-openpyxl ;;
    *) echo "$1" ;;
  esac
}

# has_tool TOOL: installed? A command, except openpyxl: the module that python3 -I imports (xlsx.py)
has_tool() {
  case $1 in
    openpyxl) need python3 && python3 -I -c 'import openpyxl' >/dev/null 2>&1 ;;
    *) need "$1" ;;
  esac
}

# tools_extra STAGE...: tools that vmbench uses outside the pre-flight checks of the stages
tools_extra() {
  echo python3    # the report at the end of a run, meta.json, hardware.json, vmbench report
  echo openpyxl   # vmbench report xlsx, XLSX=1
  echo mpstat     # CPU steal during the run
  echo tmux       # --detach
  case " $* " in *" cpu "*|*" web "*) echo curl; echo sha256sum ;; esac   # cpubench: downloaded, then verified
  case " $* " in *" mem "*) echo numactl ;; esac          # the cross-NUMA STREAM run
  if [ "${NOTIFY:-0}" = 1 ]; then echo curl; echo jq; fi  # vmbench notify at the end of the run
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
    for p in $(tools_extra "$@"); do has_tool "$p" || printf '%s\n' "$p"; done
  } | awk '!seen[$0]++'
}

# tools_apt PACKAGE...: apt-get install, as root or through sudo. No dialogs (debconf, needrestart), and it waits up
# to 5 minutes for the dpkg lock, which unattended-upgrades often holds on a VM that has just started. Returns 1 with
# TOOLS_APT_UPDATED unset when it could not even start (no sudo, apt-get update failed), 1 with it set when the
# install itself failed (apt-get has printed why).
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
  "${apt[@]}" install -y "$@"
}

# tools_next STAGE...: the setup steps that are still needed after the tools, for those stages
tools_next() {
  local p
  case " $* " in *" cpu "*|*" web "*) [ -x "$CB/cpubench" ] || echo "next: vmbench setup cpubench" ;; esac
  case " $* " in
    *" pg "*)
      if need psql; then
        check_stage pg
        for p in "${PROBLEMS[@]+"${PROBLEMS[@]}"}"; do
          case $p in *"setup-postgres-bench.sh"*) echo "next: vmbench setup postgres"; break ;; esac
        done
      fi ;;
  esac
  echo "check: vmbench list   (every stage and whether this machine is ready for it)"
}

# tools_cpubench_wanted STAGE...: cpu or web is selected, $CB/cpubench is missing and --no-cpubench was not given
tools_cpubench_wanted() {
  [ "$TOOLS_CPUBENCH" = 1 ] && [ ! -x "$CB/cpubench" ] || return 1
  case " $* " in *" cpu "*|*" web "*) return 0 ;; esac
  return 1
}

# tools_cpubench_where: the folder setup/cpubench.sh installs into (the default CB is the ~/cpubench-current link
# that it points at the new release; another CB is used as the install folder, so the stages find it there)
tools_cpubench_where() {
  if [ "$CB" = "$HOME/cpubench-current" ]; then echo "$HOME/cpubench-<release> (and the link $CB)"; else echo "$CB"; fi
}

# tools_cpubench: download cpubench as this user (never through sudo: the files must belong to the one who runs it)
tools_cpubench() {
  echo "installing cpubench into $(tools_cpubench_where) (no sudo; VERSION=<tag> pins a release)"
  if [ "$CB" = "$HOME/cpubench-current" ]; then bash "$VMBENCH_HOME/setup/cpubench.sh"
  else DIR=$CB bash "$VMBENCH_HOME/setup/cpubench.sh"; fi
  [ -x "$CB/cpubench" ] && return 0
  echo "cpubench could not be installed (see above; GitHub must be reachable); try again with: vmbench setup cpubench" >&2
  return 1
}

cmd_setup_tools() {
  local opt val add="" only="" have_only="" print=0 selected t p cb_rc=0
  TOOLS_CPUBENCH=1
  local tools=() pkgs=() left=() done_pkgs=() failed=()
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
      --no-cpubench) TOOLS_CPUBENCH=0 ;;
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
  DB_DIR=${DB_DIR:-$DATA_DIR} RAW_DEV=${RAW_DEV:-} PEER=${PEER:-} PGPORT=${PGPORT:-5433} PGDATABASE=${PGDATABASE:-bench}
  export PGPORT PGDATABASE

  mapfile -t tools < <(tools_missing "$@")
  if [ "${#tools[@]}" -eq 0 ]; then
    echo "[ok] every tool of the stages $* is installed"
    if tools_cpubench_wanted "$@"; then
      if [ "$print" = 1 ]; then echo "then: vmbench setup cpubench, into $(tools_cpubench_where)"; return 0; fi
      tools_cpubench || return 1
    fi
    [ "$print" = 1 ] || tools_next "$@"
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
    tools_cpubench_wanted "$@" && echo "then: vmbench setup cpubench, into $(tools_cpubench_where)"
    return 0
  fi

  echo "installing: ${pkgs[*]}"
  if tools_apt "${pkgs[@]}"; then
    done_pkgs=("${pkgs[@]}")
  else
    [ -n "${TOOLS_APT_UPDATED:-}" ] || return 1   # no sudo, or apt-get update failed: one try is enough
    # one package that this release does not have stops apt-get for all of them: try them one by one
    echo "the install of all of them failed; trying one package at a time"
    for p in "${pkgs[@]}"; do
      if tools_apt "$p"; then done_pkgs+=("$p")
      elif [ "$p" = 7zip ] && tools_apt p7zip-full; then done_pkgs+=(p7zip-full)   # Ubuntu 20.04, Debian 11: no 7zip
      else failed+=("$p"); fi
    done
  fi
  # Ubuntu 22.04 and Debian 12: the 7zip package has only 7zz, the cpu stage calls 7z
  if ! need 7z && [[ " ${done_pkgs[*]} " == *" 7zip "* ]]; then
    echo "7zip gave no 7z command here, adding p7zip-full"
    if tools_apt p7zip-full; then done_pkgs+=(p7zip-full); fi
  fi
  [ "${#failed[@]}" -eq 0 ] || tools_failed_msg "${failed[@]}"
  mapfile -t left < <(tools_missing "$@")
  [ "${#left[@]}" -gt 0 ] || echo "[ok] installed: ${done_pkgs[*]}"
  # cpubench does not wait for the other stages: a missing lmbench (Debian) must not leave cpu unready as well
  if tools_cpubench_wanted "$@"; then
    if need curl && need sha256sum; then tools_cpubench || cb_rc=1
    else echo "cpubench was not downloaded: it needs curl and sha256sum" >&2; cb_rc=1; fi
  fi
  if [ "${#left[@]}" -gt 0 ]; then
    echo "still missing after the install: ${left[*]}" >&2
    tools_ready_hint "$@"
    return 1
  fi
  [ "$cb_rc" = 0 ] || return 1
  tools_next "$@"
}

# tools_os_id: ID from /etc/os-release (ubuntu, debian, ...); TOOLS_OS_RELEASE names another file (tests)
# shellcheck source=/dev/null
tools_os_id() { ( . "${TOOLS_OS_RELEASE:-/etc/os-release}" 2>/dev/null; echo "${ID:-}" ); }

# tools_component OS PACKAGE: the apt component PACKAGE is in when a stock install may not have it enabled (checked
# with apt-cache policy on Ubuntu 20.04, 22.04, 24.04 and Debian 12); nothing when it is in main
tools_component() {
  case $1:$2 in
    ubuntu:lmbench) echo multiverse ;;
    ubuntu:sysbench|ubuntu:fio|ubuntu:7zip|ubuntu:p7zip-full|ubuntu:python3-openpyxl|ubuntu:iperf3|ubuntu:sockperf|\
    ubuntu:stress-ng|ubuntu:stressapptest) echo universe ;;
    debian:lmbench) echo non-free ;;
  esac
}

# tools_failed_msg PACKAGE...: the packages apt-get could not install, and the component to enable for each
tools_failed_msg() {
  local os p c in=() comps=() other=() cmd=""
  os=$(tools_os_id)
  for p; do
    c=$(tools_component "$os" "$p")
    if [ -z "$c" ]; then other+=("$p"); continue; fi
    in+=("$p in '$c'")
    [[ " ${comps[*]-} " == *" $c "* ]] || comps+=("$c")
  done
  echo "could not install: $*" >&2
  if [ "${#comps[@]}" -gt 0 ]; then
    local list; list=$(printf '%s, ' "${in[@]}"); list=${list%, }
    if [ "$os" = ubuntu ]; then
      for c in "${comps[@]}"; do cmd+="${cmd:+ && }sudo add-apt-repository -y $c"; done
      echo "  on Ubuntu $list, which may not be enabled: $cmd, then run this again" >&2
    else
      echo "  on Debian $list, which is not enabled by default: add ${comps[*]} to the Components line of" \
           "/etc/apt/sources.list.d/debian.sources (older releases: after main in /etc/apt/sources.list)," \
           "then run this again" >&2
    fi
  fi
  [ "${#other[@]}" -eq 0 ] || echo "  ${other[*]}: apt-get has no such package on this release" >&2
}

# tools_ready_hint STAGE...: after an install that left tools missing, which stages still cannot run, and how to run
# the others
tools_ready_hint() {
  local s p bad=() good=()
  for s; do
    check_stage "$s"
    for p in "${PROBLEMS[@]+"${PROBLEMS[@]}"}"; do
      case $p in *" is not installed"*) bad+=("$s"); continue 2 ;; esac
    done
    good+=("$s")
  done
  [ "${#bad[@]}" -gt 0 ] || return 0
  if [ "${#good[@]}" -gt 0 ]; then
    echo "without them ${bad[*]} cannot run here; the other stages can: vmbench run --only $(IFS=,; printf '%s' "${good[*]}")" >&2
  else
    echo "without them ${bad[*]} cannot run here" >&2
  fi
}
