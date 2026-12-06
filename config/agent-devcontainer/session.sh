#!/usr/bin/env bash
# session <command>...: how every command enters a container, as the user.
# Waits for this start's root entrypoint, applies the profile's environment,
# finishes the user's own setup once per container, then runs the command.
# Credentials arrive only in this exec's environment, so the container's
# stored configuration never holds them.
set -euo pipefail

system="${0%/bin/*}"
PATH="$system/rootfs/bin"

i=0
until [ -e /run/agent-devcontainer/ready ]; do
  i=$((i + 1))
  if [ "$i" -ge 900 ]; then
    echo "the container entrypoint did not signal readiness; see its docker logs" >&2
    exit 1
  fi
  sleep 0.2
done
# shellcheck source=/dev/null
. "$system/session-env"

# One session sets the home up; any other waits for it. Run from the home,
# with an isolated interpreter: the workspace may be an untrusted checkout.
exec 8>"$HOME/.agent-setup.lock"
flock 8
if [ ! -e "$HOME/.agent-setup-done" ]; then
  (cd "$HOME" && python3 -I /opt/post_install.py)
  : >"$HOME/.agent-setup-done"
fi
exec 8>&-

# Codex's TUI ignores CODEX_API_KEY, so exchange it for persistent ~/.codex
# credentials. The hash gate skips the round trip when the key is unchanged;
# a failed exchange is fatal, or a rotated-but-rejected key would silently
# keep using the previous login.
if [ -n "${CODEX_API_KEY:-}" ]; then
  key_hash=$(printf '%s' "$CODEX_API_KEY" | sha256sum | cut -d' ' -f1)
  hash_file="$HOME/.codex/.api-key-hash"
  if [ ! -f "$hash_file" ] || [ "$(cat "$hash_file")" != "$key_hash" ]; then
    if printf '%s' "$CODEX_API_KEY" | (cd "$HOME" && codex login --with-api-key); then
      printf '%s\n' "$key_hash" >"$hash_file"
    else
      echo "Codex API key login failed; previous credentials may be stale" >&2
      exit 1
    fi
  fi
fi

exec "$@"
