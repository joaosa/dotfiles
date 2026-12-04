#!/usr/bin/env bash
# Root PID-1 init: does every privileged action the container needs (the profiles
# set containerUser=root + overrideCommand=false so this ENTRYPOINT runs as PID
# 1), then execs CMD. The agent attaches later as remoteUser=vscode, which is
# NOT in sudoers -- moving this work here is what lets us drop vscode's sudo
# grant entirely.
#
# We deliberately do NOT `set -e`: a chown that races a not-yet-mounted volume
# must not abort before the firewall arms. Each step guards itself, and the
# firewall fails closed via apply-firewall.sh's own trap.
set -uo pipefail

log() { echo "[entrypoint] $*" >&2; }

# Every step below is root-only, and the image's final USER is vscode: running
# as root depends on the profiles setting containerUser=root. Assert it rather
# than degrade silently -- unprivileged, the chowns fail and, worse, the
# firewall never arms, which is a fail-OPEN outcome the rest of this design
# exists to prevent. Refuse to hand off instead.
if [ "$(id -u)" -ne 0 ]; then
  log "FATAL: must run as root (set containerUser=root); refusing to start"
  exit 1
fi

# Lifecycle commands may wait on this root-owned signal, set only once the
# home is linked and the firewall is settled. The Nix image's profile mounts
# the directory as a tmpfs, so a restart cannot show the last start's signal.
ready=/run/agent-devcontainer/ready
mkdir -p "${ready%/*}"
rm -f "$ready"

# 1. Volume ownership. The named volumes mount root-owned on first create; make
#    them writable by the remote user. The top-dir uid guard keeps the recursive
#    walk off the restart hot path. chown -R exits nonzero on the read-only binds
#    nested inside (e.g. ~/.claude/skills) even when the writable contents were
#    chowned, so judge success by the resulting ownership, not the exit code.
remote_uid="$(id -u vscode)"
remote_gid="$(id -g vscode)"

# 0. Home. The Nix-built image ships no home directory: Docker creates the
#    mount points root-owned, and the image's Home Manager generation still has
#    to be linked in. Once per container; an image without a generation skips it.
#    The marker is root's, outside the home, so the agent cannot rerun this.
generation=/etc/agent-devcontainer/generation
home_marker=/var/lib/agent-devcontainer/home-linked
if [ -e "$generation/home-files" ] && [ ! -e "$home_marker" ]; then
  if mkdir -p /home/vscode/.local/bin "${home_marker%/*}" \
    && cp -a --no-preserve=mode,ownership --remove-destination "$generation/home-files/." /home/vscode/ \
    && ln -sfn "$(readlink -f "$generation/home-path")" /home/vscode/.nix-profile; then
    # -xdev stays on the container's own filesystem, off the volumes and
    # binds; a file with a second link could be root's own, linked in. The
    # volumes' own mount points are left for step 1, which judges by them.
    find /home/vscode -xdev \
      \( -path /home/vscode/.claude -o -path /home/vscode/.codex -o -path /home/vscode/.config/gh \) -prune \
      -o -user 0 \( -type d -o -links 1 \) \
      -exec chown -h "$remote_uid:$remote_gid" {} + 2>/dev/null || true
    : >"$home_marker"
    log "home linked to the image's generation"
  else
    # Exit, so the next launch restarts this script and tries again.
    log "FATAL: could not link the home generation; refusing to start"
    exit 1
  fi
fi
for dir in /home/vscode/.claude /home/vscode/.codex /home/vscode/.config/gh /commandhistory; do
  [ -e "$dir" ] && [ "$(stat -c '%u' "$dir")" != "$remote_uid" ] || continue
  chown -R "$remote_uid:$remote_gid" "$dir" 2>/dev/null || true
  if [ "$(stat -c '%u' "$dir")" = "$remote_uid" ]; then
    log "fixed ownership: $dir"
  else
    log "warning: could not fix ownership of $dir"
  fi
done

# 2. Forwarded SSH agent socket. Arrives root-owned from the host-services
#    bind; scope it to vscode alone so no other in-container uid can borrow it.
#    Only the fleet profile forwards it; a missing socket is not an error here.
if [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "${SSH_AUTH_SOCK:-}" ]; then
  chown vscode:vscode "$SSH_AUTH_SOCK" 2>/dev/null || log "warning: ssh socket chown failed"
  chmod 0600 "$SSH_AUTH_SOCK" 2>/dev/null || log "warning: ssh socket chmod failed"
  log "ssh agent socket scoped to vscode"
fi

# 3. Firewall. Root already, so no sudo: call the applier directly. It reads
#    the allowlist from the root-owned baked-in file and fails closed on any
#    error via its own trap. Kept last among the privileged steps so egress is
#    locked before the container becomes reachable for work.
#    The enable flag is read from containerEnv, which is safe where the payload
#    is not: PID 1 captures it at container start, before the agent exists, so
#    the agent cannot flip it. The allowlist stays a baked 0444 file because it
#    is the attacker-chosen *content*, not a fixed on/off switch, that must be
#    immutable. Both profiles set it to 1.
if [ "${AGENT_ENABLE_FIREWALL:-0}" = "1" ]; then
  log "outbound firewall: strict"
  if ! /usr/local/bin/apply-firewall.sh; then
    # A killed applier never ran its own trap: lock down again here, and
    # refuse to start unless the drop policy is really all that is left.
    # shellcheck source=firewall-lockdown.sh
    . /usr/local/lib/firewall-lockdown.sh
    lockdown_egress
    # An unreadable IPv6 chain only passes where the kernel has no IPv6.
    v6_rules="$(ip6tables -S OUTPUT 2>/dev/null)" \
      || { grep -q . /proc/net/if_inet6 2>/dev/null || v6_rules="-P OUTPUT DROP"; }
    if [ "$(iptables -S OUTPUT 2>/dev/null)" != "-P OUTPUT DROP" ] \
      || [ "$v6_rules" != "-P OUTPUT DROP" ]; then
      log "FATAL: firewall failed to apply and egress could not be locked down"
      exit 1
    fi
    log "FATAL: firewall failed to apply; egress is locked down fail-closed"
  fi
else
  log "outbound firewall: permissive"
fi

# Drop into whatever the container was asked to run; the image's CMD defaults
# this to `sleep infinity`, the keep-alive that overrideCommand=false suppressed.
# Fall back to it explicitly too: `exec` with no args is a no-op, so an empty
# command override would otherwise let PID 1 return and stop the container.
: >"$ready"
log "init complete; container ready"
[ "$#" -gt 0 ] || set -- sleep infinity
exec "$@"
