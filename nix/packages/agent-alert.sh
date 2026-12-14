# shellcheck shell=bash
# Rings the tmux pane's terminal when its agent has stopped and nobody is watching.
# Usage: agent-alert, with the hook's JSON on stdin. tmux and ioreg come from the caller's PATH.
[[ -n "${TMUX_PANE:-}" ]] || exit 0

# Subagents and scheduled wakeups resume the session without the user.
resuming="$(jq -r '[.background_tasks[]? | select(.type != "shell" and .type != "monitor")]
  + (.session_crons // []) | length' 2>/dev/null || true)"
[[ "${resuming:-0}" == 0 ]] || exit 0

# Watched: a focused client shows this pane and there was input in the last two minutes.
watched() {
  local window idle
  window="$(tmux display-message -p -t "$TMUX_PANE" '#{window_id}')"
  tmux list-clients -F '#{client_flags} #{window_id} #{window_zoomed_flag} #{pane_id}' |
    awk -v window="$window" -v pane="$TMUX_PANE" '
      $1 ~ /(^|,)focused(,|$)/ && $2 == window && ($3 == 0 || $4 == pane) { seen = 1 }
      END { exit !seen }' || return 1
  idle="$(ioreg -c IOHIDSystem |
    awk '/HIDIdleTime/ && !n++ && $NF ~ /^[0-9]+$/ { print int($NF / 1000000000) }')" || return 1
  [[ -n "$idle" && "$idle" -lt 120 ]]
}
watched && exit 0

printf '\a' >"$(tmux display-message -p -t "$TMUX_PANE" '#{pane_tty}')"
