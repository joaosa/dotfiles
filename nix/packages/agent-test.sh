# shellcheck shell=bash disable=SC2016 # stub bodies expand when the stub runs
# Exercises `agent` against stub host tools in a throwaway $HOME.
# Usage: agent-test.sh <path-to-agent> <path-to-post-start.sh>
set -euo pipefail

agent="$1"
post_start="$2"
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
  stop) exit "${DOCKER_STOP_RC:-0}" ;;
  start) exit "${DOCKER_START_RC:-0}" ;;
  rm) exit "${DOCKER_RM_RC:-0}" ;;
  ps)
    [[ "${DOCKER_PS_RC:-0}" == 0 ]] || exit "$DOCKER_PS_RC"
    [[ -z "${DOCKER_PS:-}" ]] && exit 0
    if [[ "$*" == *-aq* ]]; then echo "$DOCKER_PS"
    elif [[ "$*" == *"{{.State}}"* ]]; then echo "$DOCKER_PS ${DOCKER_STATE:-running} ${DOCKER_SYSTEM:-}"
    elif [[ "$*" == *agent.devcontainer.system* ]]; then echo "${DOCKER_SYSTEM:-}"
    else echo table; fi ;;
  top) echo "${DOCKER_TOP:-zsh}" ;;
  image) exit "${BASE_IMAGE_RC:-0}" ;;
  import) cat >/dev/null ;;
  exec)
    printf "%s\0" "$@" >"$EXEC_LOG"
    exit "${EXEC_RC:-0}" ;;
  run)
    # Creating a container, building a system, or asking whether the store
    # holds one: it does once a build has run.
    if [[ "$2" == -d ]]; then
      [[ "${DOCKER_RUN_RC:-0}" == 0 ]] || exit "$DOCKER_RUN_RC"
      echo newcid
    elif [[ " $* " == *" -i "* ]]; then
      cat >/dev/null
      [[ "${SYSTEM_BUILD_RC:-0}" == 0 ]] || exit "$SYSTEM_BUILD_RC"
      touch "$HOME/.system-built"
    else
      [[ -e "$HOME/.system-built" ]]
    fi ;;
esac'
stub nix 'echo "nix $*" >>"$LOG"; exit "${NIX_COPY_RC:-0}"'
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
expect 1 "usage: agent trust" -- trust a b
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
expect 1 "usage: agent stop" -- stop a b
expect 1 "no org given" -- stop

# Help does not start the VM, read credentials or invoke host tools.
for option in --help -h help; do
  expect 0 "Examples (run from a repository):" -- "$option"
  has "agent fleet -- codex"
  [[ ! -s "$log" ]] || fail "help invoked host tools"
done
for subcommand in fleet audit trust ls stop doctor; do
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
  if [[ "$tool" == docker ]]; then
    PATH="$stubs" expect 1 "required command not found on PATH: docker" -- ls
    PATH="$stubs" expect 1 "required command not found on PATH: docker" -- stop --all
  fi
  mv "$stubs/$tool.disabled" "$stubs/$tool"
done

# Each profile's pinned system, and the derivation that builds it.
fleet_system="$(jq -r .fleet.system "$spec")"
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
called "docker run --rm -i --log-driver none -v agent-nix:/nix nixos/nix@sha256:"
called "docker run -d --name agent-fleet-"
called "--label=devcontainer.local_folder=$org --label=agent.devcontainer.profile=fleet --label agent.devcontainer.system=$fleet_system --label agent.devcontainer.org=acme"
called "--mount=type=bind,src=$org,dst=/workspace"
called "--mount=type=bind,src=$HOME/.claude-shared/skills,dst=/home/vscode/.claude/skills,readonly"
# The volumes keep the names the Dev Container CLI gave them.
called "src=devc-acme-fleet-claude-$(printf '%s' "{\"agent.devcontainer.profile\":\"fleet\",\"devcontainer.local_folder\":\"$org\"}" | sha256sum | python3 -c 'import sys
n, s = int(sys.stdin.read().split()[0], 16), ""
while n:
    n, r = divmod(n, 32)
    s = "0123456789abcdefghijklmnopqrstuv"[r] + s
print(s.rjust(52, "0"))'),dst=/home/vscode/.claude"
# Credentials reach the session, by name only, and never the container.
called "docker exec --interactive --user 1000:1000 --workdir /workspace --env TERM --env COLORTERM --env AGENT_TIMING --env AGENT_CLAUDE_PROFILE --env CLAUDE_CODE_OAUTH_TOKEN --env CODEX_API_KEY newcid $fleet_system/bin/session zsh | token=token-for-svc-main-padded-to-twenty-chars account=main"
if grep -F "docker run -d" "$log" | grep -qv "token=none"; then fail "a credential was in a container's environment"; fi
not_called "colima start"
not_called "colima status"
not_called "docker rm"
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
called "docker run -d --name agent-fleet-alt-"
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
exec_ends_with --workdir "/workspace/$special" --env TERM --env COLORTERM --env AGENT_TIMING \
  --env AGENT_CLAUDE_PROFILE --env CLAUDE_CODE_OAUTH_TOKEN --env CODEX_API_KEY \
  newcid "$fleet_system/bin/session" codex "$prompt" ''
expect 1 "workspace path has a character Docker's mount syntax cannot carry" -- audit "$(mkdir -p "$HOME/sandbox/audit/a,b/.git" && echo "$HOME/sandbox/audit/a,b")"
not_called "docker run"

LC_NUMERIC=de_DE.UTF-8 AGENT_TIMING=1 expect 0 "[agent timing] VM readiness:" -- fleet acme
has "[agent timing] workspace setup:"
has "[agent timing] container startup:"
[[ "$out" != *"token-for-"* ]] || fail "timing output exposed a credential"

EXEC_RC=7 expect 7 "" -- fleet acme

# An existing container on the pinned system is reused; a stopped one started.
DOCKER_PS=c1 DOCKER_SYSTEM="$fleet_system" CWD="$org" expect 0 "" -- fleet -p alt
not_called "docker run"
not_called "docker rm"
not_called "docker start"
called "c1 $fleet_system/bin/session zsh"
DOCKER_PS=c1 DOCKER_STATE=exited DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme
called "docker start c1"
not_called "docker run"
DOCKER_PS=c1 DOCKER_STATE=exited DOCKER_SYSTEM="$fleet_system" DOCKER_START_RC=1 expect 1 "could not start this workspace's container" -- fleet acme
not_called "docker exec"
# --rebuild and a system change both replace it, once the new system is there.
DOCKER_PS=c1 DOCKER_SYSTEM="$fleet_system" expect 0 "" -- fleet acme --rebuild
called "docker rm -f c1"
called "docker run -d"
DOCKER_PS=c1 DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "system changed since it was created; replacing it" -- fleet acme
called "docker rm -f c1"
called "newcid $fleet_system/bin/session zsh"
# A container from before systems carries no label: it cannot be attached.
DOCKER_PS=c1 DOCKER_TOP="node /usr/local/bin/claude" expect 0 "system changed since it was created; replacing it" -- fleet acme
called "docker rm -f c1"
# Agents at work keep their container, and its own system serves the session.
DOCKER_PS=c1 DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP="/nix/store/x-claude/bin/claude --resume" \
  expect 0 "it stays on the system it was created from" -- fleet acme
not_called "docker rm"
not_called "docker run"
called "c1 /nix/store/old-agent-system-fleet/bin/session zsh"
DOCKER_PS=c1 DOCKER_SYSTEM=/nix/store/old-agent-system-fleet DOCKER_TOP="/nix/store/x-claude/bin/claude --resume" \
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
# A build keeps the systems containers were created from.
DOCKER_PS=c1 DOCKER_SYSTEM=/nix/store/old-agent-system-fleet expect 0 "" -- fleet acme
called "$fleet_system /nix/var/nix/gcroots/agent/${fleet_system##*/} /nix/store/"
called ".drv /nix/store/old-agent-system-fleet | token=none"
DOCKER_PS=c1 DOCKER_SYSTEM="$fleet_system" DOCKER_RM_RC=1 expect 1 "could not remove this workspace's old container" -- fleet acme --rebuild
not_called "docker run -d"
DOCKER_RUN_RC=125 expect 1 "could not create this workspace's container" -- fleet acme
not_called "docker exec"
BASE_IMAGE_RC=1 expect 0 "" -- fleet acme
called "docker import - agent-base:1"

# Agents left running after the shell exits.
DOCKER_PS=c1 DOCKER_SYSTEM="$fleet_system" DOCKER_TOP="node /usr/local/bin/claude" expect 0 "agent stop acme" -- fleet acme
DOCKER_PS=c1 DOCKER_SYSTEM="$fleet_system" DOCKER_TOP="zsh" expect 0 "" -- fleet acme
[[ "$out" != *"agent stop"* ]] || fail "warned about agents with none running"

# Audit: no credentials or agent forwarding; defaults to the current directory.
rm -f "$HOME/.system-built"
CLAUDE_CODE_OAUTH_TOKEN=inherited CODEX_API_KEY=inherited CWD="$audited" expect 0 "Building this system in the audit VM" -- audit
called "compression=none $audit_drv"
called "--label=devcontainer.local_folder=$audited --label=agent.devcontainer.profile=audit --label agent.devcontainer.system=$audit_system --label agent.devcontainer.org= "
called "--mount=type=bind,src=$audited/.git,dst=/workspace/.git,readonly"
called "docker exec --interactive --user 1000:1000 --workdir /workspace --env TERM --env COLORTERM --env AGENT_TIMING newcid $audit_system/bin/session zsh | token=none account=none"
if grep -F "docker run -d" "$log" | grep -q "ssh-auth.sock"; then fail "audit was given the SSH agent"; fi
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
# A VM that shares trusted paths, or one with no managed config, is refused.
AUDIT_VM_STATUS=Running AUDIT_LEAK=1 expect 1 "the audit VM can see trusted checkouts" -- audit "$audited"
not_called "docker run"
# So is one whose host mounts are wider, or more writable, than the allowlist.
AUDIT_VM_STATUS=Running AUDIT_EXTRA_MOUNT=1 expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "docker run"
AUDIT_VM_STATUS=Running AUDIT_SKILLS_MODE=rw expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "docker run"
AUDIT_VM_STATUS=Running COLIMA_SSH_RC=255 expect 1 "" -- audit "$audited"
not_called "docker run"
rm "$HOME/.colima/audit/colima.yaml"
expect 1 "audit colima config missing" -- audit "$audited"
not_called "colima start"
not_called "docker run"
touch "$HOME/.colima/audit/colima.yaml"

# Trust, ls and stop.
CWD="$org/repo" expect 0 "" -- trust
[[ -f "$HOME/.local/state/agent-devcontainer/git-guard/acme.json" ]] || fail "trust wrote no baseline"
expect 0 "" -- ls
called "docker ps -a --filter label=agent.devcontainer.profile --format"
not_called "$audit_host"
[[ "$out" != *"audit VM:"* ]] || fail "ls listed a stopped audit VM"
AUDIT_VM_STATUS=Running expect 0 "audit VM:" -- ls
called "$default_host"
called "$audit_host"
# A stopped default VM must not hide the audit one, and an unknown state is an error.
VM_STATUS=Stopped AUDIT_VM_STATUS=Running expect 0 "default VM not running" -- ls
has "audit VM:"
not_called "$default_host"
called "$audit_host"
COLIMA_LIST_RC=1 expect 1 "could not query the default Colima VM" -- ls
not_called "docker ps"
# A failing default daemon is reported without hiding the audit VM.
AUDIT_VM_STATUS=Running DOCKER_DOWN=default expect 1 "could not list containers in the default VM" -- ls
has "audit VM:"
called "docker ps -a --filter label=agent.devcontainer.profile --format table {{.ID}}"
called "$audit_host"
DOCKER_PS=c1 CWD="$org/repo" expect 0 "stopped 1" -- stop
called "--filter label=agent.devcontainer.org=acme"
called "docker stop c1"
DOCKER_PS=$'c1\nc2' expect 0 "stopped 2" -- stop --all
called "docker stop c1 c2"
not_called "$audit_host"
# --all reaches a running audit VM; an org only has fleet containers.
DOCKER_PS=c1 AUDIT_VM_STATUS=Running expect 0 "stopped 2" -- stop --all
called "docker stop c1 | token=none account=none $audit_host"
DOCKER_PS=c1 AUDIT_VM_STATUS=Running expect 0 "stopped 1" -- stop acme
not_called "$audit_host"
DOCKER_PS=c1 VM_STATUS=Stopped AUDIT_VM_STATUS=Running expect 0 "stopped 1" -- stop --all
called "docker stop c1 | token=none account=none $audit_host"
not_called "$default_host"
DOCKER_PS=c1 COLIMA_LIST_RC=1 expect 1 "could not query the default Colima VM" -- stop --all
not_called "docker stop"
DOCKER_PS=c1 AUDIT_VM_STATUS=Running DOCKER_DOWN=default expect 1 "could not list containers in the default VM" -- stop --all
called "docker stop c1 | token=none account=none $audit_host"
has "stopped 1"
expect 0 "no agent containers" -- stop acme

# Transport failures must not look like empty container lists or start a session.
DOCKER_PS_RC=1 expect 1 "could not list containers" -- stop --all
not_called "docker stop"
[[ "$out" != *"no agent containers"* ]] || fail "Docker failure reported as empty list"
DOCKER_PS_RC=1 expect 1 "could not list containers" -- ls
DOCKER_PS_RC=1 expect 1 "could not list containers" -- fleet acme
not_called "docker run"
DOCKER_PS=c1 DOCKER_STOP_RC=1 expect 1 "could not stop containers" -- stop acme
DOCKER_INFO_RC=1 expect 1 "Docker daemon unreachable" -- fleet acme
not_called "ssh-add"
not_called "security"
not_called "docker run"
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

# Startup refresh: stub all updater commands; never contact a registry or log in.
stub claude 'echo "claude $*" >>"$LOG"; exit "${UPDATE_RC:-0}"'
stub codex 'echo "codex $*" >>"$LOG"; echo "codex-cli 1.0.0"'
stub npm 'echo "npm $*" >>"$LOG"; echo '\''{"1.0.0":"2020-01-01T00:00:00.000Z"}'\'''
stub date 'echo "2021-01-01T00:00:00.000Z"'
export AGENT_UPDATE_AGENTS=1
unset CODEX_API_KEY
stamp="$HOME/.agent-update-stamp"
attempt_stamp="$HOME/.agent-update-attempt"
startup() {
  : >"$log"
  startup_out=$(bash "$post_start" 2>&1) || fail "post-start failed: $startup_out"
}
UPDATE_RC=1 startup
called "claude update"
called "npm view"
[[ -f "$attempt_stamp" && ! -e "$stamp" ]] || fail "failed refresh recorded as success"
startup
[[ ! -s "$log" ]] || fail "refresh retried during cooldown"

# Once the cooldown expires, retry; success then suppresses checks for a day.
touch -t 202001010000 "$attempt_stamp"
startup
called "claude update"
[[ -f "$stamp" ]] || fail "successful refresh not recorded"
touch -t 202001010000 "$attempt_stamp"
startup
[[ ! -s "$log" ]] || fail "successful refresh retried within a day"
touch -t 202001010000 "$stamp"
startup
called "claude update"

# Audit stays pinned even when both stamps are old.
touch -t 202001010000 "$stamp" "$attempt_stamp"
AGENT_UPDATE_AGENTS=0 startup
[[ ! -s "$log" ]] || fail "audit attempted an update"

# Skip only updates: authentication still runs, timing omits credentials, and
# neither cooldown stamp is changed by a skipped refresh.
mkdir -p "$HOME/.codex"
before=$(stat -c '%Y' "$stamp" "$attempt_stamp")
AGENT_SKIP_UPDATE=1 AGENT_TIMING=1 CODEX_API_KEY=test-only-key startup
called "codex login --with-api-key"
not_called "npm"
not_called "claude update"
[[ "$before" == "$(stat -c '%Y' "$stamp" "$attempt_stamp")" ]] || fail "skip updated cooldown stamps"
[[ "$startup_out" == *"[devcontainer timing] agent updates:"* \
  && "$startup_out" == *"[devcontainer timing] Codex authentication:"* \
  && "$startup_out" != *"test-only-key"* ]] || fail "startup timing missing or exposed a key"
[[ -s "$HOME/.codex/.api-key-hash" ]] || fail "skip disabled authentication"

if ((fails)); then
  echo "$fails agent test(s) failed" >&2
  exit 1
fi
echo "agent tests passed"
