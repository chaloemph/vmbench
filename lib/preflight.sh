#!/usr/bin/env bash
# lib/preflight.sh - pre-flight checks and the --list table. Sourced, never executed.
#
# A stage's own check lives in its stage file (stage_<name>_check) and calls the helpers below to add to PROBLEMS.
#
#   PROBLEMS            array of reasons the stage being checked cannot run
#   check_tools T...    add "T is not installed" for each missing tool
#   check_cpubench      add a problem when $CB/cpubench is missing
#   check_target        RAW_DEV safety, or 15 GB free in DATA_DIR
#   check_db_room       room in DB_DIR for the DB-style tests of the disk stage (33 GB)
#   check_stage NAME    fill PROBLEMS by running stage_<NAME>_check
#   check_reports       fill PROBLEMS for what runs after the stages: XLSX / XLSX_LAYOUT (review.xlsx), NOTIFY
#                       (Telegram: curl, jq and the settings; under --detach the notify.env file; no network here)
#   show_stages         print the --list table (also `vmbench list`)

# shellcheck source=lib/rawdev.sh
. "$VMBENCH_HOME/lib/rawdev.sh"

PROBLEMS=()
check_tools() { local t; for t; do need "$t" || PROBLEMS+=("$t is not installed"); done; }
check_cpubench() { [ -x "$CB/cpubench" ] || PROBLEMS+=("$CB/cpubench is missing, run setup-cpubench.sh"); }
parent_of() { local d=$1; while [ ! -e "$d" ]; do d=$(dirname "$d"); done; echo "$d"; }   # DIR, or its nearest parent that exists
free_mb() { df -BM --output=avail "$(parent_of "$1")" 2>/dev/null | tail -1 | tr -dc 0-9; }   # DIR -> MB free on its file system
check_target() { # RAW_DEV, or free space for the test file
  local p free
  if [ -n "$RAW_DEV" ]; then
    p=$(raw_problem); [ -z "$p" ] || PROBLEMS+=("$p")
    return
  fi
  free=$(free_mb "$DATA_DIR"); free=$(((${free:-0} + 1023) / 1024))
  [ "$free" -ge 15 ] || PROBLEMS+=("only $free GB free for $DATA_DIR, at least 15 GB is needed")
}
# check_db_room: the DB-style tests keep all their files until the last test ends: 4 sets of 8 GB, and 1 GB to spare. The
# fio.dat of the tests before them is gone by then. What a stopped run left behind is written over, so it counts as free.
check_db_room() {
  [ "$QUICK" != 1 ] || return 0   # under 1 GB
  local need=33 free left dev old=("$DB_DIR"/{randwrite8k,randrw70,seqwrite1m,randread8k}.*)
  dev=$(stat -Lc %d "$(parent_of "$DB_DIR")" 2>/dev/null)
  [ -n "$RAW_DEV" ] || [ "$(stat -Lc %d "$(parent_of "$DATA_DIR")" 2>/dev/null)" != "$dev" ] || old+=("$DATA_DIR/fio.dat")
  free=$(free_mb "$DB_DIR")
  left=$(du -cBM -- "${old[@]}" 2>/dev/null | tail -1 | cut -f1 | tr -dc 0-9)
  free=$(((${free:-0} + ${left:-0}) / 1024))
  [ "$free" -ge "$need" ] || PROBLEMS+=("only $free GB free for $DB_DIR, the DB-style tests need $need GB: free some space, or set DB_DIR to a folder on a larger disk")
}
check_stage() { # fills PROBLEMS with what stops this stage from running
  PROBLEMS=()
  if declare -F "stage_${1}_check" >/dev/null; then "stage_${1}_check"; fi
}

# check_reports: review.xlsx at the end of the run needs openpyxl for python3 -I, and a layout that parses
check_reports() {
  PROBLEMS=()
  check_notify
  [ "${XLSX:-0}" = 1 ] || return 0
  if ! need python3; then PROBLEMS+=("XLSX=1 needs python3"); return; fi
  python3 -I -c 'import openpyxl' 2>/dev/null \
    || PROBLEMS+=("XLSX=1 needs openpyxl for python3 -I: sudo apt-get install python3-openpyxl (pip install --user is not seen)")
  [ -n "${XLSX_LAYOUT:-}" ] || return 0
  if [ ! -f "$XLSX_LAYOUT" ] || [ ! -r "$XLSX_LAYOUT" ]; then PROBLEMS+=("XLSX_LAYOUT: $XLSX_LAYOUT is not a readable file"); return; fi
  local err
  err=$(python3 -I "$VMBENCH_HOME/xlsx.py" --check-layout "$XLSX_LAYOUT" 2>&1 >/dev/null) || PROBLEMS+=("XLSX_LAYOUT: ${err#error: }")
}

# check_notify: NOTIFY=1 sends the summary at the end, so everything it needs must be there before the run starts.
# A --detach run does not get TELEGRAM_* (the launcher file is plain text in the result folder): it needs notify.env.
check_notify() {
  [ "${NOTIFY:-0}" = 1 ] || return 0
  need curl || PROBLEMS+=("NOTIFY=1 needs curl")
  need jq || PROBLEMS+=("NOTIFY=1 needs jq")
  if [ -n "${DETACH:-}" ]; then
    ( unset TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID; notify_config 2>/dev/null ) \
      || PROBLEMS+=("NOTIFY=1 with --detach needs $(notify_env_file) (mode 600) with TELEGRAM_BOT_TOKEN= and TELEGRAM_CHAT_ID= lines: the environment is not passed into the tmux session")
  elif ! notify_config; then
    PROBLEMS+=("NOTIFY=1: $NOTIFY_PROBLEM")
  fi
}

show_stages() {
  local s rows when time
  printf '%-7s %-12s %-8s %-12s %s\n' STAGE METRICS DEFAULT TIME READY
  for s in $ALL_STAGES; do
    when=$("stage_${s}_default"); time=$("stage_${s}_time")
    rows=$(metric_table | grep -c "^$s\.")
    check_stage "$s"
    if [ ${#PROBLEMS[@]} -eq 0 ]; then
      printf '%-7s %-12s %-8s %-12s %s\n' "$s" "$rows" "$when" "$time" yes
    else
      printf '%-7s %-12s %-8s %-12s no: %s\n' "$s" "$rows" "$when" "$time" "${PROBLEMS[0]}"
      for ((i = 1; i < ${#PROBLEMS[@]}; i++)); do printf '%43s %s\n' "" "${PROBLEMS[$i]}"; done
    fi
  done
  echo
  echo "TIME: cpu, mem, disk, web were measured on 8 vCPU VMs with an 8 GB test file; cpu, mem and web grow with the"
  echo "      rounds (--rounds N, now cpu $ROUNDS, mem $MEM_ROUNDS, web $WEB_ROUNDS), disk only with --disk-rounds N (now $DISK_ROUNDS),"
  echo "      pg only with PG_ROUNDS=N (now ${PG_ROUNDS:-1}, plus the data load once)."
  echo "      pg and net come from the test durations in this script and have not been timed on a real run."
  echo "      The nvme stage is 9 min plus about 46 min per disk of NVME_DEVS (now $(nvme_dev_count)); the sustain stage is"
  echo "      SUSTAIN_MINUTES + SUSTAIN_50_MINUTES (now $SUSTAIN_MINUTES + $SUSTAIN_50_MINUTES) plus 2 min idle; neither has been timed on a real machine."
}
