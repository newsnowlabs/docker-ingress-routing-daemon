# shellcheck shell=bash
# Helpers for the swarm test harness, sourced by tests/swarm/run.
#
# The harness creates every Docker object with a name from unique() and the labels in LABELS,
# so that concurrent runs on one host do not collide, and so that cleanup() finds and removes the
# objects of this run, and reap_stale() those of runs that ended without cleaning up.
#
# Every check counts towards the run's result. A failed check logs the output that explains it;
# at exit, a failed run also calls the hook failure_dump(), which the harness defines, before
# anything is removed.

LABEL=dird-test

# Set by the harness before it sources this file, or defaulted here.
RUN_ID=${RUN_ID:-$(date +%Y%m%d-%H%M%S)-$$}
RESULTS=${RESULTS:-${TMPDIR:-/tmp}/dird-tests/$RUN_ID}
VERBOSE=${VERBOSE:-0}
KEEP=${KEEP:-0}

# The deadline, in seconds, of each docker command that run_docker runs.
DOCKER_TIMEOUT=${DOCKER_TIMEOUT:-120}

mkdir -p "$RESULTS"
LOG="$RESULTS/run.log"
CHECKS="$RESULTS/checks.tsv"
: >"$CHECKS"

FAILURES=0
PASSES=0

# Write a timestamped line to the terminal and to the run's log.
log() {
  printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$LOG" >&2
}

# Write a line to the run's log, and to the terminal only with --verbose.
log_detail() {
  if [ "$VERBOSE" = "1" ]; then
    log "  $*"
  else
    printf '%s   %s\n' "$(date +%H:%M:%S)" "$*" >>"$LOG"
  fi
}

# Log the last lines of a text (from stdin) under a title, indented.
log_excerpt() {
  local title="$1" lines="${2:-30}"
  log "$title"
  tail -n "$lines" | cut -c1-300 | sed 's/^/    | /' | tee -a "$LOG" >&2
}

die() {
  log "ERROR: $*"
  exit 2
}

# Print a Docker object name unique to this run.
unique() {
  echo "dird-$RUN_ID-$1" | tr -c 'a-zA-Z0-9_.\n-' '-'
}

# The label options for every Docker object of this run.
LABELS=(--label "$LABEL.run=$RUN_ID" --label "$LABEL.created=$(date +%s)")

# Run docker with a deadline; on expiry, print which command timed out and return 124.
# --foreground keeps docker in the terminal's process group, so that an interactive stdin works.
run_docker() {
  local rc=0
  timeout --foreground -k 10 "$DOCKER_TIMEOUT" docker "$@" || rc=$?
  if [ $rc -eq 124 ]; then
    echo "Timed out after ${DOCKER_TIMEOUT}s: docker $*" >&2
  fi
  return $rc
}

# Record a check's result.
record() {
  local result="$1" desc="$2"
  printf '%s\t%s\n' "$result" "$desc" >>"$CHECKS"
  if [ "$result" = "PASS" ]; then
    PASSES=$((PASSES + 1))
    log "PASS: $desc"
  else
    FAILURES=$((FAILURES + 1))
    log "FAIL: $desc"
  fi
}

# check_eq DESC EXPECTED ACTUAL [CONTEXT_FUNCTION]
# Pass if ACTUAL equals EXPECTED. On failure, log both and, if given, the output of
# CONTEXT_FUNCTION, which runs only then.
check_eq() {
  local desc="$1" expected="$2" actual="$3" context="${4:-}"
  if [ "$expected" = "$actual" ]; then
    record PASS "$desc"
    return 0
  fi
  record FAIL "$desc"
  log "  expected: '$expected'"
  log "  actual:   '$actual'"
  [ -n "$context" ] && "$context" 2>&1 | log_excerpt "  context ($context):"
  return 1
}

# check DESC COMMAND...
# Pass if COMMAND succeeds. On failure, log its exit status and the end of its output.
check() {
  local desc="$1"; shift
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  log_detail "$desc: exit $rc"
  if [ $rc -eq 0 ]; then
    record PASS "$desc"
    return 0
  fi
  record FAIL "$desc"
  printf '%s\n' "$out" | log_excerpt "  exit status $rc; output of: $*"
  return 1
}

# wait_for DESC TIMEOUT_SECS COMMAND...
# Run COMMAND once a second until it succeeds. On timeout, log the last attempt's exit status
# and the end of its output, and return 1. A wait is not a check: the caller decides what a
# timeout means.
wait_for() {
  local desc="$1" timeout="$2"; shift 2
  local deadline=$((SECONDS + timeout)) out rc
  log_detail "Waiting up to ${timeout}s: $desc"
  while :; do
    rc=0
    out=$("$@" 2>&1) || rc=$?
    [ $rc -eq 0 ] && { log_detail "Done: $desc"; return 0; }
    [ $SECONDS -ge $deadline ] && break
    sleep 1
  done
  log "Timed out after ${timeout}s: $desc"
  printf '%s\n' "$out" | log_excerpt "  last attempt: exit status $rc; output of: $*" 10
  return 1
}

# Remove this run's containers, networks, volumes and images.
cleanup() {
  local filter="label=$LABEL.run=$RUN_ID"
  docker ps -aq --filter "$filter" | xargs -r docker rm -f >/dev/null 2>&1
  docker network ls -q --filter "$filter" | xargs -r docker network rm >/dev/null 2>&1
  docker volume ls -q --filter "$filter" | xargs -r docker volume rm -f >/dev/null 2>&1
  docker image ls -q --filter "$filter" | sort -u | xargs -r docker image rm -f >/dev/null 2>&1
  return 0
}

# Remove the objects of runs that started more than MAX_AGE seconds ago (default: 6 hours) and
# did not clean up, e.g. because the host rebooted. Objects of runs still in progress are newer.
reap_stale() {
  local max_age="${1:-21600}" now id created kind
  now=$(date +%s)
  for kind in container network volume; do
    docker $kind ls -q --filter "label=$LABEL.run" 2>/dev/null |
      while read -r id; do
        created=$(docker $kind inspect --format "{{index .Labels \"$LABEL.created\"}}" "$id" 2>/dev/null)
        [ -n "$created" ] && [ $((now - created)) -gt "$max_age" ] || continue
        log_detail "Removing stale $kind $id"
        case $kind in
          container) docker rm -f "$id" ;;
          *) docker $kind rm "$id" ;;
        esac >/dev/null 2>&1
      done
  done
  return 0
}

# Write the results summary, and on failure call the harness's failure_dump hook before the
# objects that explain the failure are removed.
on_exit() {
  local rc=$?
  trap - EXIT
  if [ $rc -ne 0 ] && [ $rc -ne 77 ] || [ $FAILURES -gt 0 ]; then
    if declare -F failure_dump >/dev/null; then
      log "The run failed: collecting the state that explains it into $RESULTS/dump"
      failure_dump || log "failure_dump itself failed"
    fi
  fi
  if [ "$KEEP" = "1" ]; then
    log "Keeping this run's objects (--keep): remove them with: $0 --cleanup $RUN_ID"
  else
    cleanup
  fi
  log "Checks: $PASSES passed, $FAILURES failed. Results: $RESULTS"
  if [ $rc -eq 0 ] && [ $FAILURES -gt 0 ]; then
    rc=1
  fi
  exit $rc
}

on_signal() {
  log "Interrupted"
  exit 130
}

trap on_exit EXIT
trap on_signal INT TERM HUP

# End the run as skipped, with a reason.
skip() {
  log "SKIP: $*"
  exit 77
}
