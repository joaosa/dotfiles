#!/usr/bin/env bash
# Root PID-1 init, run from the profile's system directory in the read-only
# Nix store: builds the root filesystem, links the home, arms the firewall,
# signals readiness, then execs the command. Sessions enter later as vscode,
# which is not in sudoers, through that directory's `session`.
#
# We deliberately do NOT `set -e`: a chown that races a not-yet-mounted volume
# must not abort before the firewall arms. Each step guards itself, and the
# firewall fails closed via apply-firewall.sh's own trap.
set -uo pipefail

system="${0%/bin/*}"
PATH="$system/rootfs/bin"

log() { echo "[entrypoint] $*" >&2; }

# Every step below is root-only. Unprivileged, the firewall would never arm,
# which is the fail-open outcome this design exists to prevent.
if [ "$(id -u)" -ne 0 ]; then
  log "FATAL: must run as root; refusing to start"
  exit 1
fi

# Sessions wait on this root-owned signal, set only once the home is linked
# and the firewall is settled. Its directory is a tmpfs, so a restart cannot
# show the last start's signal.
ready=/run/agent-devcontainer/ready
mkdir -p "${ready%/*}"
rm -f "$ready"

# 0. Root filesystem. The base image is empty; everything comes from the
#    system directory, as root-owned files the user cannot change.
if ! { cp -af "$system/rootfs/." / \
  && mkdir -p /tmp /var/tmp /var/empty /root /workspace \
  && chmod 1777 /tmp /var/tmp \
  && ln -sfn ../run /var/run; }; then
  log "FATAL: could not build the root filesystem; refusing to start"
  exit 1
fi
# shellcheck source=/dev/null
. "$system/init-env"

# 1. Home. The mount points arrive root-owned, and the system's Home Manager
#    generation still has to be linked in. Once per container: the marker is
#    root's, outside the home, so the agent cannot rerun this.
remote_uid="$(id -u vscode)"
remote_gid="$(id -g vscode)"

generation="$system/home"
home_marker=/var/lib/agent-devcontainer/home-linked
if [ ! -e "$home_marker" ]; then
  if mkdir -p /home/vscode/.local/bin "${home_marker%/*}" \
    && cp -a --no-preserve=mode,ownership --remove-destination "$generation/home-files/." /home/vscode/ \
    && ln -sfn "$(readlink -f "$generation/home-path")" /home/vscode/.nix-profile; then
    # -xdev stays on the container's own filesystem, off the volumes and
    # binds; a file with a second link could be root's own, linked in. The
    # volumes' own mount points are left for step 2, which judges by them.
    find /home/vscode -xdev \
      \( -path /home/vscode/.claude -o -path /home/vscode/.codex -o -path /home/vscode/.config/gh \) -prune \
      -o -user 0 \( -type d -o -links 1 \) \
      -exec chown -h "$remote_uid:$remote_gid" {} + 2>/dev/null || true
    : >"$home_marker"
    log "home linked to the system's generation"
  else
    # Exit, so the next launch restarts this script and tries again.
    log "FATAL: could not link the home generation; refusing to start"
    exit 1
  fi
fi
# 2. Volume ownership. The named volumes mount root-owned on first create; make
#    them writable by the user. The top-dir uid guard keeps the recursive walk
#    off the restart hot path. chown -R exits nonzero on the read-only binds
#    nested inside (e.g. ~/.claude/skills) even when the writable contents were
#    chowned, so judge success by the resulting ownership, not the exit code.
for dir in /home/vscode/.claude /home/vscode/.codex /home/vscode/.config/gh /commandhistory; do
  [ -e "$dir" ] && [ "$(stat -c '%u' "$dir")" != "$remote_uid" ] || continue
  chown -R "$remote_uid:$remote_gid" "$dir" 2>/dev/null || true
  if [ "$(stat -c '%u' "$dir")" = "$remote_uid" ]; then
    log "fixed ownership: $dir"
  else
    log "warning: could not fix ownership of $dir"
  fi
done

# 3. Forwarded SSH agent socket. Arrives root-owned from the host-services
#    bind; scope it to vscode alone so no other in-container uid can borrow it.
#    Only the fleet profile forwards it; a missing socket is not an error here.
if [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "${SSH_AUTH_SOCK:-}" ]; then
  chown vscode:vscode "$SSH_AUTH_SOCK" 2>/dev/null || log "warning: ssh socket chown failed"
  chmod 0600 "$SSH_AUTH_SOCK" 2>/dev/null || log "warning: ssh socket chmod failed"
  log "ssh agent socket scoped to vscode"
fi

# 4. Firewall. The applier reads the allowlist from the root-owned files step
#    0 installed and fails closed on any error via its own trap. Kept last
#    among the privileged steps so egress is locked before any session runs.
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

# Run what the container was asked to, or keep it alive for sessions: `exec`
# with no arguments is a no-op, and PID 1 returning would stop the container.
: >"$ready"
log "init complete; container ready"
[ "$#" -gt 0 ] || set -- sleep infinity
exec "$@"
