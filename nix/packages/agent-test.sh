# shellcheck shell=bash disable=SC2016 # stub bodies expand when the stub runs
# Exercises `agent` against stub host tools in a throwaway $HOME.
# Usage: agent-test.sh <path-to-agent>
set -euo pipefail

agent="$1"
spec="$(sed -n 's/^AGENT_SPEC=//p' "$(realpath "$agent")")"
work="$(mktemp -d)"
export HOME="$work/home" USER=tester
log="$work/calls.log"
exec_log="$work/exec-args"
stubs="$work/bin"
org="$HOME/ghq/github.com/acme"
audited="$HOME/sandbox/audit/audited"
default_host="host=unix://$HOME/.colima/default/docker.sock"
audit_host="host=unix://$HOME/.colima/audit/docker.sock"
mkdir -p "$org/repo/sub" "$HOME/plain" "$HOME/sandbox/audit/plain" "$HOME/.colima/default" \
  "$HOME/.colima/audit" "$HOME/.ssh" "$stubs"
git -C "$org/repo" init -q
git init -q "$audited"
touch "$HOME/.colima/audit/colima.yaml"
touch "$HOME/.ssh/id_ed25519.pub"
cat >"$HOME/.colima/default/colima.yaml" <<'EOF'
cpu: 8
memory: 32
runtime: docker
mounts:
  - location: ~/ghq
    writable: true
  - location: ~/sandbox
    writable: true
EOF

stub() {
  printf '#!%s\n%s\n' "$(command -v bash)" "$2" >"$stubs/$1"
  chmod +x "$stubs/$1"
}
# colima ssh -- <cmd> runs <cmd> locally, so the VM mount probe sees this tree.
stub colima 'echo "colima $*" >>"$LOG"
case "$1" in
  ssh)
    [[ "${COLIMA_SSH_RC:-0}" == 0 ]] || exit "$COLIMA_SSH_RC"
    profile="$3"
    shift 4
    if [[ "$1" == mount && "$profile" == audit ]]; then
      echo "a on $HOME/sandbox/audit type virtiofs (rw,relatime)"
      echo "c on $HOME/.claude-shared/skills type virtiofs (${AUDIT_SKILLS_MODE:-ro},relatime)"
      echo "vz-rosetta on /mnt/lima-rosetta type virtiofs (rw,relatime)"
      [[ -z "${AUDIT_EXTRA_MOUNT:-}" ]] || echo "d on $HOME/sandbox type virtiofs (rw,relatime)"
      exit 0
    fi
    # The stub runs probes locally, where every host path exists; the audit VM
    # sees none of the paths it must hide unless AUDIT_LEAK is set.
    [[ "$1" == sh && "$profile" == audit && "$3" != '\''test ! -e "$1"'\'' && -z "${AUDIT_LEAK:-}" ]] && exec "${@:1:6}"
    [[ "$1" == sh && "$3" == '\''test ! -e "$1"'\'' ]] && exit "${VM_HIDES_RC:-0}"
    [[ "$1" == sh ]] && exec "${@//\/run\/host-services\/ssh-auth.sock/}"
    [[ "$1" == test && "$3" == /run/* ]] && exit 0
    [[ "$1" == test && "$3" == */.ssh ]] && exit 1
    [[ "$1" == mount ]] && { echo "x on $HOME/ghq type virtiofs (rw)"; exit 0; }
    exec "$@" ;;
  list)
    [[ "${COLIMA_LIST_RC:-0}" == 0 ]] || exit "$COLIMA_LIST_RC"
    echo "{\"name\":\"default\",\"status\":\"${VM_STATUS:-Running}\",\"cpus\":${VM_CPUS:-8},\"memory\":34359738368}"
    echo "{\"name\":\"audit\",\"status\":\"${AUDIT_VM_STATUS:-Stopped}\"}"
    echo "{\"name\":\"another\",\"status\":\"${OTHER_VM_STATUS:-Stopped}\"}" ;;
  start) exit "${COLIMA_START_RC:-0}" ;;
esac'
stub ssh-add 'echo "ssh-add $*" >>"$LOG"; [[ "$1" == -l ]] && echo "256 SHA256:fp key (ED25519)"; exit 0'
stub ssh-keygen 'echo "256 SHA256:fp key (ED25519)"'
stub security 'echo "security $*" >>"$LOG"; [[ "$*" == *codex* ]] && exit 44; echo "token-for-${*: -2:1}-padded-to-twenty-chars"'
# The log line carries what a session would receive from the launcher.
stub docker 'echo "docker $* | token=${CLAUDE_CODE_OAUTH_TOKEN:-none} account=${AGENT_CLAUDE_PROFILE:-none} host=${DOCKER_HOST:-} ctx=${DOCKER_CONTEXT:-}" >>"$LOG"
[[ -n "${DOCKER_DOWN:-}" && "${DOCKER_HOST:-}" == *"/$DOCKER_DOWN/"* ]] && exit 1
case "$1" in
  info) exit "${DOCKER_INFO_RC:-0}" ;;
  start) exit "${DOCKER_START_RC:-0}" ;;
  rm) exit "${DOCKER_RM_RC:-0}" ;;
  ps)
    # Whether the launch still holds a lock when the exit check lists containers.
    [[ -z "${PS_LOCK_PROBE:-}" || "$*" != *-aq* ]] || lock_state "$PS_LOCK_PROBE" >"$HOME/.ps-lock-probe"
    [[ "${DOCKER_PS_RC:-0}" == 0 ]] || exit "$DOCKER_PS_RC"
    # Asked once whether another builder holds the name; then it is gone.
    if [[ "$*" == *agent-nix-builder* ]]; then
      [[ ! -e "$HOME/.builder-busy" ]] || { rm "$HOME/.builder-busy"; echo otherbuilder; }
      exit 0
    fi
    # What an interrupted replacement leaves: its successor, listed first as
    # the newest, and its predecessor.
    [[ -z "${DOCKER_STAGED:-}" || "$*" != *"{{.State}}"* ]] || echo "$DOCKER_STAGED stagedcid running ${DOCKER_SPEC:-}"
    [[ -z "${DOCKER_OLD:-}" || "$*" != *"{{.State}}"* ]] || echo "$DOCKER_OLD oldcid running old /nix/store/old-agent-system-fleet"
    [[ -z "${DOCKER_PS:-}" ]] && exit 0
    if [[ "$*" == *-aq* ]]; then echo "$DOCKER_PS"
    elif [[ "$*" == *"{{.State}}"* ]]; then echo "agent-workspace $DOCKER_PS ${DOCKER_STATE:-running} ${DOCKER_SPEC:-} ${DOCKER_SYSTEM:-}"
    elif [[ "$*" == *agent.devcontainer.system* ]]; then echo "${DOCKER_SYSTEM:-}"
    else echo table; fi ;;
  # Like Docker, which refuses a process listing without the pid column.
  top) [[ "${DOCKER_TOP_RC:-0}" == 0 && "$*" == *"-eo pid,"* ]] || exit 1; echo "${DOCKER_TOP:-zsh}" ;;
  inspect)
    # A successor runs unless NEW_STOPPED says its entrypoint gave up.
    if [[ "${*: -1}" == newcid ]]; then [[ -z "${NEW_STOPPED:-}" ]] && echo true || echo false
    else [[ "${DOCKER_STATE:-running}" == running ]] && echo true || echo false; fi ;;
  image) exit "${BASE_IMAGE_RC:-0}" ;;
  import) cat >/dev/null ;;
  exec)
    # The launcher asking whether a successor is ready, which is no session.
    [[ "$*" != *" -e /run/agent-devcontainer/ready" ]] || exit "${READY_RC:-0}"
    printf "%s\0" "$@" >"$EXEC_LOG"
    # Whether the session holds its workspace lock, and only shared.
    [[ -z "${LOCK_PROBE:-}" ]] || lock_state "$LOCK_PROBE" >"$HOME/.lock-probe"
    exit "${EXEC_RC:-0}" ;;
  create)
    [[ "${DOCKER_CREATE_RC:-0}" == 0 ]] || exit "$DOCKER_CREATE_RC"
    [[ -z "${SYSTEM_COLLECTED:-}" ]] || rm -f "$HOME/.system-built"
    echo newcid ;;
  # Fails when the new name ends as DOCKER_RENAME_FAIL does.
  rename) [[ -z "${DOCKER_RENAME_FAIL:-}" || "$3" != *"$DOCKER_RENAME_FAIL" ]] ;;
  run)
    # Building a system, or asking whether the store holds one: it does once
    # a build has run.
    if [[ " $* " == *" -i "* ]]; then
      # Like Docker, which refuses a name another container holds.
      [[ ! -e "$HOME/.builder-busy" ]] || exit 125
      cat >/dev/null
      [[ "${SYSTEM_BUILD_RC:-0}" == 0 ]] || exit "$SYSTEM_BUILD_RC"
      touch "$HOME/.system-built"
    else
      [[ -e "$HOME/.system-built" ]]
    fi ;;
esac'
stub nix 'echo "nix $*" >>"$LOG"; exit "${NIX_COPY_RC:-0}"'
# lock_state <file>: free, shared or exclusive, by what another opener may take.
stub lock_state 'exec python3 -c "import fcntl, sys
def takes(kind):
    with open(sys.argv[1], \"a\") as f:
        try: fcntl.flock(f, kind | fcntl.LOCK_NB)
        except OSError: return False
        return True
print(\"free\" if takes(fcntl.LOCK_EX) else \"shared\" if takes(fcntl.LOCK_SH) else \"exclusive\")" "$1"'
export PATH="$stubs:$PATH" LOG="$log" EXEC_LOG="$exec_log"

fails=0
fail() {
  echo "FAIL: $*" >&2
  fails=$((fails + 1))
}
# The session's command line: everything after the system's session script.
session_is() {
  local -a args
  local i
  mapfile -d '' -t args < "$exec_log"
  for i in "${!args[@]}"; do
    [[ "${args[$i]}" != */bin/session ]] || break
  done
  [[ "${args[*]:i+1}" == "$*" && $((${#args[@]} - i - 1)) == "$#" ]] \
    || fail "session command differs: ${args[*]:i+1} (want: $*)"
}
# expect <want-rc> <output-substring> -- <agent args...>; runs in $CWD.
expect() {
  local want="$1" needle="$2" rc=0
  shift 3
  : >"$log"
  : >"$exec_log"
  out="$(cd "${CWD:-$work}" && "$agent" "$@" 2>&1)" || rc=$?
  [[ "$rc" == "$want" && "$out" == *"$needle"* ]] \
    || fail "agent $* -> rc=$rc (want $want), output: $out (want: $needle)"
}
called() { grep -qF -- "$1" "$log" || fail "no call matching: $1 in: $(cat "$log")"; }
not_called() { if grep -qF -- "$1" "$log"; then fail "unexpected call matching: $1"; fi; }
has() { [[ "$out" == *"$1"* ]] || fail "output lacks: $1 in: $out"; }
# cli_id <sorted compact labels>: the Dev Container CLI's id for them, worked
# out apart from the launcher: their SHA-256 as 52 base-32 digits.
cli_id() {
  printf '%s' "$1" | sha256sum | python3 -c 'import sys
n, s = int(sys.stdin.read().split()[0], 16), ""
while n:
    n, r = divmod(n, 32)
    s = "0123456789abcdefghijklmnopqrstuv"[r] + s
print(s.rjust(52, "0"))'
}
# Compare argument boundaries too: whitespace and shell syntax must survive.
exec_ends_with() {
  local -a args
  local offset arg
  mapfile -d '' -t args < "$exec_log"
  offset=$((${#args[@]} - $#))
  ((offset >= 0)) || { fail "too few exec arguments"; return; }
  for arg in "$@"; do
    [[ "${args[$offset]}" == "$arg" ]] || fail "exec argument $offset differs: ${args[$offset]} (want: $arg)"
    offset=$((offset + 1))
  done
}

# Argument handling.
expect 1 "usage: agent fleet" --
expect 1 "agent doctor" -- bogus
expect 1 "unknown agent fleet option: --bogus" -- fleet --bogus acme
expect 1 "usage: agent fleet" -- fleet acme other
expect 1 "unknown Claude profile 'nope' (use alt|main)" -- fleet -p nope acme
expect 1 "invalid Claude profile" -- fleet -p 'a b' acme
expect 1 "org must be one safe path component: ../x" -- fleet ../x
expect 1 "no safe org directory" -- fleet missing
expect 1 "no org given" -- fleet
# Former subcommands are unknown now.
for gone in trust ls stop; do
  expect 1 "usage: agent fleet" -- "$gone"
  [[ "$out" != *"agent $gone"* ]] || fail "usage still names $gone"
done
expect 1 "usage: agent audit" -- audit a b
expect 1 "usage: agent audit" -- audit --bogus
expect 1 "no safe directory" -- audit "$HOME/nope"
expect 1 "not a git checkout" -- audit "$HOME/sandbox/audit/plain"
CWD="$HOME/sandbox/audit/plain" expect 1 "not a git checkout" -- audit
# The audit VM shares only ~/sandbox/audit, so other local targets are refused.
expect 1 "shares only ~/sandbox/audit; not under it: $HOME/plain" -- audit "$HOME/plain"
has "agent audit <url>"
expect 1 "shares only ~/sandbox/audit" -- audit "$org/repo"
[[ ! -s "$log" ]] || fail "refused audit target invoked host tools"
CWD="$org/repo" expect 1 "shares only ~/sandbox/audit" -- audit

# Help does not start the VM, read credentials or invoke host tools.
for option in --help -h help; do
  expect 0 "Examples (run from a repository):" -- "$option"
  has "agent fleet -- codex"
  [[ ! -s "$log" ]] || fail "help invoked host tools"
done
for subcommand in fleet audit doctor; do
  for option in --help -h; do
    expect 0 "usage: agent $subcommand" -- "$subcommand" "$option"
    [[ ! -s "$log" ]] || fail "$subcommand help invoked host tools"
  done
  expect 0 "usage: agent $subcommand" -- help "$subcommand"
  [[ ! -s "$log" ]] || fail "help $subcommand invoked host tools"
done
expect 1 "unknown help command: extra" -- help extra
expect 1 "usage: agent help [command]" -- help fleet extra
expect 1 "usage: agent --help" -- --help extra

# All required host tools are checked before starting the VM or loading keys.
# A restricted PATH prevents an installed host tool from masking a missing stub.
for tool in colima docker nix ssh-add; do
  mv "$stubs/$tool" "$stubs/$tool.disabled"
  PATH="$stubs" expect 1 "required command not found on PATH: $tool" -- fleet acme
  [[ ! -s "$log" ]] || fail "missing $tool allowed fleet side effects"
  PATH="$stubs" expect 0 "usage: agent fleet" -- fleet --help
  [[ ! -s "$log" ]] || fail "help with missing $tool invoked host tools"
  if [[ "$tool" != ssh-add ]]; then
    PATH="$stubs" expect 1 "required command not found on PATH: $tool" -- audit "$audited"
    [[ ! -s "$log" ]] || fail "missing $tool allowed audit side effects"
  fi
  mv "$stubs/$tool.disabled" "$stubs/$tool"
done

# Each profile's pinned system, and the derivation that builds it.
fleet_system="$(jq -r .fleet.system "$spec")"
fleet_id="$(jq -r .fleet.id "$spec")"
[[ "$fleet_id" =~ ^[0-9a-f]{64}$ && "$fleet_id" != "$(jq -r .audit.id "$spec")" ]] || fail "no container spec id: $fleet_id"
audit_system="$(jq -r .audit.system "$spec")"
audit_drv="$(jq -r .audit.drv "$spec")"
[[ "$fleet_system" == /nix/store/*-agent-system-fleet && "$audit_system" == /nix/store/*-agent-system-audit \
  && "$audit_drv" == /nix/store/*.drv ]] || fail "no pinned systems: $fleet_system $audit_system $audit_drv"
# Both profiles keep the shared hardening; only fleet is given credentials
# and the SSH agent, and only audit hides .git from writes.
for profile in fleet audit; do
  jq -e --arg p "$profile" '.[$p] as $s | $s.run as $run
    | ($run | index("--cap-drop=ALL")) != null
    and ($run | index("--security-opt=no-new-privileges")) != null
    and ($run | index("--user=0:0")) != null
    and ($run | index("--entrypoint=" + $s.system + "/bin/init")) != null
    and ($run | index("--mount=type=volume,src=agent-nix,dst=/nix/store,volume-subpath=store,readonly")) != null
    and ($run | index("--mount=type=volume,src=devc-@BASENAME@-" + $p + "-bashhistory-@ID@,dst=/commandhistory")) != null
    and ($run | any(contains("-" + $p + "-claude-@ID@,dst=/home/vscode/.claude")))
    and ($run | any(endswith("/files/.claude/CLAUDE.md,readonly")))
    and ($run | any(contains("--privileged") or contains("SYS_ADMIN") or contains("unconfined")) | not)
    and ($run | any(contains("dst=/workspace/.git,readonly"))) == ($p == "audit")
    and ($run | any(contains("ssh-auth.sock"))) == ($p == "fleet")
    and ($run | any(endswith("/files/.ssh/id_ed25519.pub,readonly"))) == ($p == "fleet")
    and ($s.forward == if $p == "fleet" then ["AGENT_CLAUDE_PROFILE", "CLAUDE_CODE_OAUTH_TOKEN", "CODEX_API_KEY"] else [] end)
  ' "$spec" >/dev/null || fail "$profile lost a shared or profile-specific setting"
done

# Help belonging to the launched command passes through the -- separator.
expect 0 "" -- fleet acme -- codex --help
session_is codex --help
expect 0 "" -- audit "$audited" -- claude --help
session_is claude --help

# Fleet launch, explicit and inferred org, custom command. With no container
# and no system in the VM's store, the pinned derivation is built there first.
rm -f "$HOME/.system-built"
expect 0 "Building this system in the default VM" -- fleet acme
called "nix --extra-experimental-features nix-command copy --to file://"
called "docker run --rm -i --name agent-nix-builder --log-driver none -v agent-nix:/nix nixos/nix@sha256:"
called "docker create --name agent-fleet-"
name="$(sed -n 's/^docker create --name \([^ ]*\)\.new .*/\1/p' "$log")"
lock="$HOME/.local/state/agent-devcontainer/locks/$name.lock"
setup="$HOME/.local/state/agent-devcontainer/locks/$name.setup"
called "docker start newcid"
called "docker rename newcid $name |"
not_called "docker rm"
called "--label=devcontainer.local_folder=$org --label=agent.devcontainer.profile=fleet --label=agent.devcontainer.spec=$fleet_id --label=agent.devcontainer.system=$fleet_system --label=agent.devcontainer.org=acme"
called "--mount=type=bind,src=$org,dst=/workspace"
called "--mount=type=bind,src=$HOME/.claude-shared/skills,dst=/home/vscode/.claude/skills,readonly"
# The volumes keep the names the Dev Container CLI gave them.
called "src=devc-acme-fleet-claude-$(cli_id "{\"agent.devcontainer.profile\":\"fleet\",\"devcontainer.local_folder\":\"$org\"}"),dst=/home/vscode/.claude"
# Credentials reach the session, by name only, and never the container.
called "docker exec --interactive --user 1000:1000 --workdir /workspace --env TZ=UTC --env TERM --env COLORTERM --env AGENT_TIMING --env AGENT_CLAUDE_PROFILE --env CLAUDE_CODE_OAUTH_TOKEN --env CODEX_API_KEY newcid $fleet_system/bin/session zsh | token=token-for-svc-main-padded-to-twenty-chars account=main"
if grep -F "docker create" "$log" | grep -qv "token=none"; then fail "a credential was in a container's environment"; fi
not_called "colima start"
not_called "colima status"
not_called "claude-profile="
# Fleet is pinned to the default VM whatever the ambient Docker settings say.
called "docker info | token=none account=none $default_host ctx="
not_called "$audit_host"
DOCKER_HOST=unix:///elsewhere DOCKER_CONTEXT=colima-audit expect 0 "" -- fleet acme
not_called "elsewhere"
not_called "ctx=colima-audit"
# The store holds the system now, so nothing is built.
not_called "nix --extra"
not_called "docker run --rm -i"

CWD="$org/repo/sub" expect 0 "" -- fleet --alt -- claude --resume
called "--label=agent.devcontainer.profile=fleet-alt --label=agent.devcontainer.claude-profile=alt"
called "docker create --name agent-fleet-alt-"
called "src=devc-acme-fleet-codex-$(cli_id "{\"agent.devcontainer.claude-profile\":\"alt\",\"agent.devcontainer.profile\":\"fleet-alt\",\"devcontainer.local_folder\":\"$org\"}"),dst=/home/vscode/.codex"
called "--workdir /workspace/repo/sub "
called "session claude --resume | token=token-for-svc-alt-padded-to-twenty-chars account=alt"
session_is claude --resume

# Default shells preserve the directory too.
CWD="$org/repo" expect 0 "" -- fleet
called "--workdir /workspace/repo "
session_is zsh
CWD="$org" expect 0 "" -- fleet
called "--workdir /workspace "

# Explicitly selecting an org preserves context only when inside that org.
mkdir -p "$HOME/ghq/github.com/acme-other/repo"
CWD="$HOME/ghq/github.com/acme-other/repo" expect 0 "" -- fleet acme -- codex
called "--workdir /workspace "
session_is codex

# Quoted paths, prompts and empty arguments are passed literally.
special='repo with spaces; $HOME'
mkdir -p "$org/$special"
prompt='keep $(touch unwanted) and "quotes" literal'
CWD="$org/$special" expect 0 "" -- fleet acme -- codex "$prompt" ''
exec_ends_with --workdir "/workspace/$special" --env TZ=UTC --env TERM --env COLORTERM --env AGENT_TIMING \
  --env AGENT_CLAUDE_PROFILE --env CLAUDE_CODE_OAUTH_TOKEN --env CODEX_API_KEY \
  newcid "$fleet_system/bin/session" codex "$prompt" ''
expect 1 "workspace path has a character Docker's mount syntax cannot carry" -- audit "$(mkdir -p "$HOME/sandbox/audit/a,b/.git" && echo "$HOME/sandbox/audit/a,b")"
not_called "docker run"
not_called "docker create"

LC_NUMERIC=de_DE.UTF-8 AGENT_TIMING=1 expect 0 "[agent timing] VM readiness:" -- fleet acme
has "[agent timing] workspace setup:"
has "[agent timing] container startup:"
[[ "$out" != *"token-for-"* ]] || fail "timing output exposed a credential"

EXEC_RC=7 expect 7 "" -- fleet acme

# An existing container on the pinned system is reused; a stopped one started.
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" CWD="$org" expect 0 "" -- fleet -p alt
not_called "docker run"
not_called "docker create"
not_called "docker rm"
not_called "docker start"
called "c1 $fleet_system/bin/session zsh"
DOCKER_PS=c1 DOCKER_STATE=exited DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme
called "docker start c1"
not_called "docker run"
not_called "docker create"
DOCKER_PS=c1 DOCKER_STATE=exited DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_START_RC=1 expect 1 "could not start this workspace's container" -- fleet acme
not_called "docker exec"
# --rebuild and a system change both replace it, once the new system is there.
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme --rebuild
called "docker rm -f c1"
called "docker create"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "system changed since it was created; replacing it" -- fleet acme
called "docker rm -f c1"
called "newcid $fleet_system/bin/session zsh"
# The same system run with other arguments is a change too.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM="$fleet_system" expect 0 "replacing it" -- fleet acme
called "docker rm -f c1"
# A container from before systems carries no labels and cannot be attached:
# it is replaced, unless agents are at work in it.
DOCKER_PS=c1 expect 0 "system changed since it was created; replacing it" -- fleet acme
called "docker rm -f c1"
DOCKER_PS=c1 DOCKER_TOP="node /usr/local/bin/claude" expect 1 "predates this launcher and cannot be attached" -- fleet acme
not_called "docker rm"
not_called "docker exec"
DOCKER_PS=c1 DOCKER_TOP="node /usr/local/bin/claude" expect 0 "" -- fleet acme --rebuild
called "docker rm -f c1"
# Nor is one whose processes cannot be listed.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP_RC=1 \
  expect 1 "could not tell whether agents are running" -- fleet acme
not_called "docker rm"
not_called "docker exec"
# A stopped container has none, by its state now and not when it was listed.
DOCKER_PS=c1 DOCKER_STATE=exited DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP_RC=1 \
  expect 0 "replacing it" -- fleet acme
called "docker rm -f c1"
# The host's timezone follows each session; a path keeps a placeholder-like name.
TZ=Europe/Lisbon DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme
called "--env TZ=Europe/Lisbon "
mkdir -p "$HOME/sandbox/audit/@HOME@/.git"
expect 0 "" -- audit "$HOME/sandbox/audit/@HOME@"
called "--mount=type=bind,src=$HOME/sandbox/audit/@HOME@,dst=/workspace "
# Agents at work keep their container, and its own system serves the session.
# That needs no build, so a system that cannot be built does not lock them out.
rm -f "$HOME/.system-built"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP="/nix/store/x-claude/bin/claude --resume" \
  SYSTEM_BUILD_RC=1 expect 0 "it stays on the system it was created from" -- fleet acme
not_called "docker rm"
not_called "docker create"
called "c1 /nix/store/old-agent-system-fleet/bin/session zsh"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP="/nix/store/x-claude/bin/claude --resume" \
  expect 0 "" -- fleet acme --rebuild
called "docker rm -f c1"
# Nothing is removed unless its replacement can be built and created.
rm -f "$HOME/.system-built"
DOCKER_PS=c1 SYSTEM_BUILD_RC=1 expect 1 "could not build this system in the default VM" -- fleet acme
not_called "docker rm"
not_called "docker exec"
DOCKER_PS=c1 NIX_COPY_RC=1 expect 1 "could not build this system in the default VM" -- fleet acme
not_called "docker run --rm -i"
not_called "docker rm"
# A build waits for another one in the same VM, then runs. Refused with no
# other builder there, it is tried once more and then fails.
touch "$HOME/.builder-busy"
expect 0 "Another build is running in the default VM; waiting for it." -- fleet acme
[[ "$(grep -c -- "--name agent-nix-builder" "$log")" == 2 ]] || fail "a build did not retry after waiting"
called "docker create"
rm -f "$HOME/.system-built"
SYSTEM_BUILD_RC=125 expect 1 "remove a leftover builder: docker rm -f agent-nix-builder" -- fleet acme
[[ "$(grep -c -- "--name agent-nix-builder" "$log")" == 2 ]] || fail "a refused build was not tried exactly once more"
# A build keeps the systems containers were created from.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "" -- fleet acme
called "$fleet_system /nix/var/nix/gcroots/agent/${fleet_system##*/} /nix/store/"
called ".drv ! -name old-agent-system-fleet | token=none"
# The old container stands until its successor is ready and has taken the
# name: a successor that fails at any step before that is dropped alone.
old_kept() {
  not_called "docker rm -f c1"
  not_called "/bin/session"
}
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_CREATE_RC=125 \
  expect 1 "could not create this workspace's container" -- fleet acme
old_kept
not_called "docker rename"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_START_RC=1 \
  expect 1 "could not start this workspace's new container" -- fleet acme
old_kept
called "docker rm -f newcid"
not_called "docker rename"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet SYSTEM_COLLECTED=1 \
  expect 1 "store lost this system while its container was created" -- fleet acme
old_kept
called "docker rm -f newcid"
touch "$HOME/.system-built"
# So is one whose entrypoint stops, or is still not ready when time runs out.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet READY_RC=1 NEW_STOPPED=1 \
  expect 1 "new container did not become ready" -- fleet acme
old_kept
called "docker logs --tail 20 newcid"
called "docker rm -f newcid"
not_called "docker rename"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet READY_RC=1 AGENT_READY_TIMEOUT=0 \
  expect 1 "new container did not become ready" -- fleet acme
old_kept
called "docker inspect -f {{.State.Running}} newcid"
called "docker rm -f newcid"
not_called "docker rename"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_RENAME_FAIL=.old \
  expect 1 "could not set this workspace's old container aside" -- fleet acme
old_kept
called "docker rm -f newcid"
# The old container takes its name back when the successor cannot have it.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_RENAME_FAIL="$name" \
  expect 1 "could not name this workspace's new container" -- fleet acme
old_kept
called "docker rename c1 $name.old |"
called "docker rename c1 $name |"
called "docker rm -f newcid"
# It is removed last, in this order; one that stays is left to the next launch.
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "" -- fleet acme
[[ "$(grep -oE "docker (create|start newcid|exec newcid|rename [^ ]+ [^ ]+|rm -f c1)" "$log" | cut -d' ' -f2 | tr '\n' ' ')" == "create start exec rename rename rm " ]] \
  || fail "replacement steps out of order: $(grep -E "docker (create|start|rename|rm)" "$log")"
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_RM_RC=1 \
  expect 0 "could not remove this workspace's old container; the next launch tries again" -- fleet acme --rebuild
called "newcid $fleet_system/bin/session zsh"
# What an interrupted replacement left is dropped: a successor that never took
# the name, and a predecessor whose successor did.
DOCKER_STAGED="$name.new" DOCKER_OLD="$name.old" DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme
called "docker rm -f stagedcid"
called "docker rm -f oldcid"
called "c1 $fleet_system/bin/session zsh"
not_called "docker create"
DOCKER_STAGED="$name.new" DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_RM_RC=1 \
  expect 0 "could not remove a container an interrupted launch left (stagedcid)" -- fleet acme
called "c1 $fleet_system/bin/session zsh"
# A predecessor with no successor is still the workspace's container, and
# keeps the name it was set aside under until it is replaced.
DOCKER_OLD="$name.old" expect 0 "system changed since it was created; replacing it" -- fleet acme
not_called "docker rename oldcid"
called "docker rename newcid $name |"
called "docker rm -f oldcid"
called "newcid $fleet_system/bin/session zsh"
# A session holds its workspace's lock, shared, for as long as it is attached,
# and nothing holds the setup lock by then.
LOCK_PROBE="$lock" expect 0 "" -- fleet acme
[[ "$(cat "$HOME/.lock-probe")" == shared ]] || fail "the session's lock is $(cat "$HOME/.lock-probe"), not shared"
LOCK_PROBE="$setup" expect 0 "" -- fleet acme
[[ "$(cat "$HOME/.lock-probe")" == free ]] || fail "a session kept the setup lock"
[[ "$(lock_state "$lock")" == free ]] || fail "a launch that ended kept the workspace's lock"
# A launch that failed holds neither lock while the exit check runs.
for held_lock in "$setup" "$lock"; do
  PS_LOCK_PROBE="$held_lock" DOCKER_CREATE_RC=125 expect 1 "could not create this workspace's container" -- fleet acme
  [[ "$(cat "$HOME/.ps-lock-probe")" == free ]] || fail "a failed launch kept ${held_lock##*/} into the exit check"
done
# hold_lock <file> <LOCK_SH|LOCK_EX>: hold it as another launch would, for a
# minute at most, until release_lock.
hold_lock() {
  local tries=0
  rm -f "$work/locked"
  python3 -c 'import fcntl, pathlib, sys, time
f = open(sys.argv[1], "a")
fcntl.flock(f, getattr(fcntl, sys.argv[2]))
pathlib.Path(sys.argv[3]).touch()
time.sleep(60)' "$1" "$2" "$work/locked" &
  holder=$!
  until [[ -e "$work/locked" ]]; do
    tries=$((tries + 1))
    if ! kill -0 "$holder" 2>/dev/null || ((tries >= 600)); then
      fail "no lock holder"
      return 1
    fi
    sleep 0.05
  done
}
release_lock() {
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
}
# A container is not replaced under another open session, unless --rebuild asks.
hold_lock "$lock" LOCK_SH
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet \
  expect 0 "Another session is open in this workspace's container, so it stays on the system it was created from" -- fleet acme
not_called "docker rm"
not_called "docker create"
called "c1 /nix/store/old-agent-system-fleet/bin/session zsh"
DOCKER_PS=c1 expect 1 "Another session is open in this workspace's container, which predates this launcher" -- fleet acme
not_called "docker rm"
DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "" -- fleet acme --rebuild
called "docker rm -f c1"
release_lock
# Launches set a workspace's container up one at a time: a second one waits,
# --rebuild included, and lists the containers only once the first is done.
hold_lock "$setup" LOCK_EX
: >"$log"
(cd "$work" && DOCKER_PS=c1 DOCKER_SPEC=old DOCKER_SYSTEM=/nix/store/old-agent-system-fleet "$agent" fleet acme --rebuild >"$work/waiting.out" 2>&1) &
waiter=$!
tries=0
until grep -qF "Another launch is setting up this workspace's container; waiting for it." "$work/waiting.out" 2>/dev/null; do
  tries=$((tries + 1))
  if ! kill -0 "$waiter" 2>/dev/null || ((tries >= 600)); then
    fail "a second launch did not wait: $(cat "$work/waiting.out")"
    break
  fi
  sleep 0.05
done
not_called "docker ps -a --filter label=devcontainer.local_folder"
release_lock
wait "$waiter" || fail "the waiting launch failed: $(cat "$work/waiting.out")"
called "docker rm -f c1"
BASE_IMAGE_RC=1 expect 0 "" -- fleet acme
called "docker import - agent-base:1"
# A system collected by a concurrent build while its container was created
# fails the launch, and the next one builds it again.
SYSTEM_COLLECTED=1 expect 1 "store lost this system while its container was created" -- fleet acme
called "docker rm -f newcid"
not_called "docker exec"
expect 0 "Building this system in the default VM" -- fleet acme

# Agents left running after the shell exits.
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_TOP="node /usr/local/bin/claude" expect 0 "Stop it with: docker -H unix://$HOME/.colima/default/docker.sock stop c1" -- fleet acme
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_TOP="zsh" expect 0 "" -- fleet acme
[[ "$out" != *"Stop it with"* ]] || fail "warned about agents with none running"

# Audit: no credentials or agent forwarding; defaults to the current directory.
rm -f "$HOME/.system-built"
CLAUDE_CODE_OAUTH_TOKEN=inherited CODEX_API_KEY=inherited CWD="$audited" expect 0 "Building this system in the audit VM" -- audit
called "compression=none $audit_drv"
called "--label=devcontainer.local_folder=$audited --label=agent.devcontainer.profile=audit --label=agent.devcontainer.spec=$(jq -r .audit.id "$spec") --label=agent.devcontainer.system=$audit_system --label=agent.devcontainer.org= "
called "--mount=type=bind,src=$audited/.git,dst=/workspace/.git,readonly"
called "docker exec --interactive --user 1000:1000 --workdir /workspace --env TZ=UTC --env TERM --env COLORTERM --env AGENT_TIMING newcid $audit_system/bin/session zsh | token=none account=none"
if grep -F "docker create" "$log" | grep -q "ssh-auth.sock"; then fail "audit was given the SSH agent"; fi
not_called "security find"
not_called "ssh-add"
# Its own VM: started without the SSH agent or the active context, and every
# docker call addressed to it, never to the fleet VM.
called "colima start --profile audit --activate=false --ssh-agent=false"
not_called "colima start --ssh-agent"
called "colima ssh --profile audit -- sh -c"
called "docker info | token=inherited account=none $audit_host ctx="
not_called "$default_host"
AUDIT_VM_STATUS=Running DOCKER_HOST=unix:///elsewhere DOCKER_CONTEXT=colima expect 0 "" -- audit "$audited" -- codex
session_is codex
not_called "colima start"
not_called "elsewhere"
not_called "ctx=colima"
not_called "$default_host"
not_called "nix --extra"
AUDIT_VM_STATUS=Stopped COLIMA_START_RC=1 expect 1 "could not start the audit Colima VM" -- audit "$audited"
not_called "docker run"
not_called "docker create"
# A VM that shares trusted paths, or one with no managed config, is refused.
AUDIT_VM_STATUS=Running AUDIT_LEAK=1 expect 1 "the audit VM can see trusted checkouts" -- audit "$audited"
not_called "docker run"
not_called "docker create"
# So is one whose host mounts are wider, or more writable, than the allowlist.
AUDIT_VM_STATUS=Running AUDIT_EXTRA_MOUNT=1 expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "docker run"
not_called "docker create"
AUDIT_VM_STATUS=Running AUDIT_SKILLS_MODE=rw expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "docker run"
not_called "docker create"
AUDIT_VM_STATUS=Running COLIMA_SSH_RC=255 expect 1 "" -- audit "$audited"
not_called "docker run"
not_called "docker create"
rm "$HOME/.colima/audit/colima.yaml"
expect 1 "audit colima config missing" -- audit "$audited"
not_called "colima start"
not_called "docker run"
not_called "docker create"
touch "$HOME/.colima/audit/colima.yaml"

# Git guard: fleet lists executable .git changes, and only an answer typed at
# a terminal after the question accepts them.
# on_tty <answers> <agent args...>: run agent on a terminal from the repo,
# with y typed ahead, answering each question with the next comma-separated
# line, after running $BEFORE_ANSWER if set.
on_tty() {
  : >"$log"
  out="$(cd "$org/repo" && python3 -c 'import os, pty, subprocess, sys
answers = sys.argv[1].split(",")
pid, fd = pty.fork()
if pid == 0:
    os.execv(sys.argv[2], sys.argv[2:])
os.write(fd, b"y\n")
seen, asked = b"", 0
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    seen += chunk
    if seen.count(b"[y/N] ") > asked:
        if os.environ.get("BEFORE_ANSWER"):
            subprocess.run(["bash", "-c", os.environ["BEFORE_ANSWER"]], check=True)
        os.write(fd, (answers[asked] if asked < len(answers) else "").encode() + b"\n")
        asked += 1
status = os.waitpid(pid, 0)[1]
sys.stdout.write(seen.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(status))' "$@" 2>&1)" || fail "agent on a terminal failed: $out"
}
questions() { grep -o '\[y/N\] ' <<<"$out" | wc -l | tr -d ' '; }
state="$HOME/.local/state/agent-devcontainer/git-guard/acme.json"
[[ -f "$state" ]] || fail "fleet recorded no baseline"
printf '#!/bin/sh\n' >"$org/repo/.git/hooks/pre-commit"
baseline="$(cat "$state")"
expect 0 "repo: hook pre-commit added" -- fleet acme <<<y
has "Launch agent fleet from a terminal to accept them."
[[ "$out" != *"[y/N]"* ]] || fail "asked without a terminal"
on_tty n "$agent" fleet
has "Not accepted; agent fleet asks again next time."
[[ "$(questions)" == 2 ]] || fail "wanted a question at launch and on exit: $out"
# No question on exit while agents can still write.
DOCKER_PS=c1 DOCKER_SPEC="$fleet_id" DOCKER_SYSTEM="$fleet_system" DOCKER_TOP="node /usr/local/bin/claude" on_tty n "$agent" fleet
[[ "$(questions)" == 1 ]] || fail "asked on exit with agents running: $out"
# Every Claude profile's container shares the org's checkouts.
called "docker ps -aq --filter label=agent.devcontainer.profile --filter label=agent.devcontainer.org=acme"
has "Stop it with: docker -H"
[[ "$(cat "$state")" == "$baseline" ]] || fail "baseline changed without an accepting answer"
on_tty yes "$agent" fleet
has "baseline recorded"
[[ "$(questions)" == 1 ]] || fail "asked again after accepting: $out"
[[ "$(cat "$state")" == *pre-commit* ]] || fail "accepting recorded no baseline"
expect 0 "" -- fleet acme
[[ "$out" != *"devc-git-guard"* ]] || fail "accepted changes flagged again"
# A removal is a change, so accepting it makes a re-addition new again.
rm "$org/repo/.git/hooks/pre-commit"
expect 0 "repo: hook pre-commit removed" -- fleet acme <<<y
on_tty yes "$agent" fleet
has "baseline recorded"
printf '#!/bin/sh\n' >"$org/repo/.git/hooks/pre-commit"
expect 0 "repo: hook pre-commit added" -- fleet acme <<<y
# Checkout-chosen names cannot drive the terminal.
evil="$org/repo/.git/hooks/"$'evil\e[2J'
printf '#!/bin/sh\n' >"$evil"
expect 0 'hook evil\x1b[2J added' -- fleet acme <<<y
[[ "$out" != *$'\e[2J'* ]] || fail "printed a raw escape sequence"
rm "$evil"
on_tty yes "$agent" fleet
has "baseline recorded"
# An accept from another terminal while this one asked is never overwritten.
touch "$org/repo/.git/hooks/post-merge"
# The other terminal records what accepting the new hook would: its digest.
BEFORE_ANSWER="python3 -c 'import json, sys
state = json.load(open(sys.argv[1]))
state[\"repo\"][\"hooks\"][\"post-merge\"] = \"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"
json.dump(state, open(sys.argv[1], \"w\"))' '$state'" on_tty yes "$agent" fleet
has "the baseline changed meanwhile"
[[ "$(questions)" == 1 ]] || fail "asked again on exit after another terminal accepted: $out"
[[ "$out" != *Traceback* ]] || fail "guard crashed: $out"
[[ "$(cat "$state")" == *post-merge* ]] || fail "overwrote another terminal's baseline"
rm "$org/repo/.git/hooks/post-merge"
expect 0 "repo: hook post-merge removed" -- fleet acme <<<y
on_tty yes "$agent" fleet
# A removed checkout is reported as such, and a malformed baseline is an error.
mkdir -p "$org/gone"
git -C "$org/gone" init -q
printf '#!/bin/sh\n' >"$org/gone/.git/hooks/pre-push"
on_tty yes "$agent" fleet
[[ "$(cat "$state")" == *pre-push* ]] || fail "accepting a new checkout recorded no baseline"
rm -rf "$org/gone"
expect 0 "gone: removed" -- fleet acme <<<y
has "gone: hook pre-push removed"
on_tty yes "$agent" fleet
echo '{"repo": {}}' >"$state"
expect 0 "malformed baseline" -- fleet acme <<<y
[[ "$out" != *Traceback* ]] || fail "guard crashed on a malformed baseline: $out"
rm "$state"
expect 0 "baseline recorded" -- fleet acme

# Transport failures must not look like empty container lists or start a session.
DOCKER_PS_RC=1 expect 1 "could not list containers" -- fleet acme
not_called "docker run"
not_called "docker create"
DOCKER_INFO_RC=1 expect 1 "Docker daemon unreachable" -- fleet acme
not_called "ssh-add"
not_called "security"
not_called "docker run"
not_called "docker create"
VM_STATUS=Stopped OTHER_VM_STATUS=Running COLIMA_START_RC=1 expect 1 "could not start Colima" -- fleet acme
not_called "docker info"

# Doctor: optional secrets warn, mismatches fail.
expect 1 "FAIL  VM mounts $HOME/sandbox (restart colima after changing mounts)" -- doctor
has "ok    colima VM running"$'\n'
has "ok    VM resources match colima.yaml"
has "ok    VM mounts $HOME/ghq"
has "ok    host ~/.ssh hidden from the VM"
has "ok    SSH agent socket forwarded"
has "ok    signing key loaded"
has "ok    keychain item svc-alt"
has "warn  keychain item codex-api-key missing"
has "skip  audit VM not running"
has "ok    nix installed"
has "1 check(s) failed"
# A running audit VM is checked for the things it must not share.
AUDIT_VM_STATUS=Running expect 1 "1 check(s) failed" -- doctor
has "ok    audit Docker daemon reachable"
has "ok    audit VM shares only its allowed mounts"
has "ok    org checkouts hidden from the audit VM"
has "ok    host ~/.ssh hidden from the audit VM"
has "ok    no SSH agent socket in the audit VM"
AUDIT_VM_STATUS=Running AUDIT_EXTRA_MOUNT=1 expect 1 "FAIL  audit VM shares only its allowed mounts" -- doctor
AUDIT_VM_STATUS=Running VM_HIDES_RC=1 expect 1 "FAIL  org checkouts hidden from the audit VM" -- doctor
has "FAIL  no SSH agent socket in the audit VM"
COLIMA_LIST_RC=1 expect 1 "FAIL  audit VM state readable" -- doctor
[[ "$out" != *"skip  audit VM not running"* ]] || fail "unknown audit VM state reported as stopped"
rm "$HOME/.colima/audit/colima.yaml"
expect 1 "FAIL  audit colima config readable: $HOME/.colima/audit/colima.yaml" -- doctor
touch "$HOME/.colima/audit/colima.yaml"
mv "$HOME/.colima/default/colima.yaml" "$work/colima.yaml"
expect 1 "FAIL  colima config readable: $HOME/.colima/default/colima.yaml"$'\n' -- doctor
mv "$work/colima.yaml" "$HOME/.colima/default/colima.yaml"
VM_CPUS=2 expect 1 "FAIL  VM resources match colima.yaml (restart colima after changing them)" -- doctor
DOCKER_INFO_RC=1 expect 1 "FAIL  Docker daemon reachable" -- doctor
VM_STATUS=Stopped OTHER_VM_STATUS=Running expect 1 "FAIL  colima VM running" -- doctor
COLIMA_SSH_RC=255 expect 1 "FAIL  VM mount list readable" -- doctor
has "FAIL  host ~/.ssh hidden from the VM"
has "ok    keychain item svc-alt"

if ((fails)); then
  echo "$fails agent test(s) failed" >&2
  exit 1
fi
echo "agent tests passed"
