# shellcheck shell=bash disable=SC2016 # stub bodies expand when the stub runs
# Runs agent-alert against stub tmux and ioreg.
# Usage: agent-alert-test.sh <agent-alert.sh>
set -euo pipefail

script="$1"
work="$(realpath "$(mktemp -d)")"
stubs="$work/bin"
tty="$work/tty"
mkdir -p "$stubs"
fails=0
stub() {
  printf '#!%s\n%s\n' "$(command -v bash)" "$2" >"$stubs/$1"
  chmod +x "$stubs/$1"
}
stub tmux 'case "$*" in
  list-clients*) printf "%s\n" "$CLIENTS" ;;
  *pane_tty*) echo "$PANE_TTY" ;;
  *) echo "@1" ;;
esac'
stub ioreg '[[ -n "${NO_IOREG:-}" ]] || echo "    | |   \"HIDIdleTime\" = ${IDLE_RAW:-$((IDLE * 1000000000))}"
exit "${IOREG_RC:-0}"'

# check <name> <ring|quiet> <payload> [VAR=value...]: the pane is %1 in window @1.
check() {
  local name="$1" want="$2" payload="$3" got=quiet
  shift 3
  : >"$tty"
  env PATH="$stubs:$PATH" PANE_TTY="$tty" TMUX_PANE=%1 IDLE=0 \
    CLIENTS='attached,UTF-8 @1 0 %1' "$@" \
    bash -euo pipefail "$script" <<<"$payload" || got="exit $?"
  [[ ! -s "$tty" ]] || got=ring
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: $name: wanted $want, got $got" >&2
    fails=$((fails + 1))
  fi
}

focused='attached,focused,UTF-8'
subagent='{"background_tasks":[{"id":"t1","type":"subagent","status":"running"}],"session_crons":[]}'
shell='{"background_tasks":[{"id":"t1","type":"shell","status":"running"}],"session_crons":[]}'
wakeup='{"background_tasks":[],"session_crons":[{"id":"c1","recurring":false}]}'

check "an unfocused client" ring '{}'
check "a focused client on the pane" quiet '{}' CLIENTS="$focused @1 0 %1"
check "a focused client on a split of the window" quiet '{}' CLIENTS="$focused @1 0 %2"
check "a focused client on another window" ring '{}' CLIENTS="$focused @2 0 %9"
check "a focused client zoomed on another pane" ring '{}' CLIENTS="$focused @1 1 %2"
check "a focused client zoomed on the pane" quiet '{}' CLIENTS="$focused @1 1 %1"
check "a second client that is focused" quiet '{}' CLIENTS=$'attached,UTF-8 @2 0 %9\n'"$focused @1 0 %1"
check "a focused client left idle" ring '{}' CLIENTS="$focused @1 0 %1" IDLE=300
check "a focused client with no idle reading" ring '{}' CLIENTS="$focused @1 0 %1" NO_IOREG=1
check "a focused client with a malformed idle reading" ring '{}' CLIENTS="$focused @1 0 %1" IDLE_RAW=soon
check "a focused client when the idle lookup fails" ring '{}' CLIENTS="$focused @1 0 %1" IOREG_RC=1
check "no clients" ring '{}' CLIENTS=
check "a running subagent" quiet "$subagent"
check "a scheduled wakeup" quiet "$wakeup"
check "a background shell" ring "$shell"
check "a permission prompt" ring '{"notification_type":"permission_prompt"}'
check "an unreadable payload" ring 'not json'
check "outside tmux" quiet '{}' TMUX_PANE=

rm -rf "$work"
[[ "$fails" -eq 0 ]] || exit 1
echo "agent-alert: all checks passed"
