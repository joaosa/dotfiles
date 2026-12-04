# shellcheck shell=bash disable=SC2016 # stub bodies expand when the stub runs
# Exercises `agent` against stub host tools in a throwaway $HOME.
# Usage: agent-test.sh <path-to-agent> <path-to-post-start.sh>
set -euo pipefail

agent="$1"
post_start="$2"
dotfiles="$3"
devc="$(sed -n 's/^AGENT_DEVC=//p' "$(realpath "$agent")")"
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
      echo "b on $HOME/.cache/agent-devcontainer/audit type virtiofs (${AUDIT_CACHE_MODE:-ro},relatime)"
      echo "c on $HOME/.claude-shared/skills type virtiofs (ro,relatime)"
      echo "vz-rosetta on /mnt/lima-rosetta type virtiofs (rw,relatime)"
      [[ -z "${AUDIT_EXTRA_MOUNT:-}" ]] || echo "d on $HOME/sandbox type virtiofs (rw,relatime)"
      exit 0
    fi
    # The stub runs probes locally, where every host path exists; the audit VM
    # sees none of the paths it must hide unless AUDIT_LEAK is set.
    [[ "$1" == sh && -n "${VM_BIND_RC:-}" && "$3" == *"exit 6"* ]] && exit "$VM_BIND_RC"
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
stub devcontainer 'echo "devcontainer $* | token=${CLAUDE_CODE_OAUTH_TOKEN:-none} dotfiles=${DOTFILES_PATH:-} org=${AGENT_ORG:-} devc=${AGENT_DEVC:-} skip_update=${AGENT_SKIP_UPDATE:-0} host=${DOCKER_HOST:-} ctx=${DOCKER_CONTEXT:-}" >>"$LOG"
if [[ "$1" == exec ]]; then
  printf "%s\0" "$@" >"$EXEC_LOG"
  exit "${EXEC_RC:-0}"
fi
[[ "$1" != up || -n "${UP_NO_ID:-}" ]] || echo "{\"outcome\":\"success\",\"containerId\":\"cid123\"}"
exit 0'
stub docker 'echo "docker $* | host=${DOCKER_HOST:-} ctx=${DOCKER_CONTEXT:-}" >>"$LOG"
[[ -n "${DOCKER_DOWN:-}" && "${DOCKER_HOST:-}" == *"/$DOCKER_DOWN/"* ]] && exit 1
case "$1" in
  info) exit "${DOCKER_INFO_RC:-0}" ;;
  stop) exit "${DOCKER_STOP_RC:-0}" ;;
  ps)
    [[ "${DOCKER_PS_RC:-0}" == 0 ]] || exit "$DOCKER_PS_RC"
    [[ -z "${DOCKER_PS:-}" ]] && exit 0
    if [[ "$*" == *-aq* ]]; then echo "$DOCKER_PS"
    elif [[ "$*" == *agent.devcontainer.devc* ]]; then echo "$DOCKER_PS ${DOCKER_DEVC:-}"
    else echo table; fi ;;
  top) echo "${DOCKER_TOP:-zsh}" ;;
  inspect)
    [[ -z "${CONTAINER_GONE:-}" ]] || { echo "Error: No such object: cid123" >&2; exit 1; }
    [[ -z "${INSPECT_ERROR:-}" ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
    echo "${CONTAINER_RUNNING:-true}" ;;
  # The pinned image exists once a build has loaded it.
  image)
    case "$2" in
      ls) printf "%s\n" agent-audit:superseded "${KEEP_REF:-}" ;;
      rm) ;;
      *) [[ -e "$HOME/.image-loaded" ]] ;;
    esac ;;
  run)
    if [[ " $* " == *" df "* ]]; then
      printf "%s\n" "Filesystem 1024-blocks Used Available Capacity Mounted" "/dev/vdb1 1 1 ${VM_FREE_KB:-99999999} 1% /nix"
      exit 0
    fi
    cat >/dev/null; exit "${IMAGE_BUILD_RC:-0}" ;;
  create) [[ -z "${IMAGE_UNPACK_FAIL:-}" ]] && echo probe ;;
  load) cat >/dev/null; [[ -n "${IMAGE_LOAD_NOOP:-}" ]] || touch "$HOME/.image-loaded" ;;
esac'
stub nix 'echo "nix $*" >>"$LOG"; exit "${NIX_COPY_RC:-0}"'
export PATH="$stubs:$PATH" LOG="$log" EXEC_LOG="$exec_log"

fails=0
fail() {
  echo "FAIL: $*" >&2
  fails=$((fails + 1))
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
for tool in devcontainer colima docker ssh-add nix; do
  if [[ "$tool" == nix ]]; then
    mv "$stubs/$tool" "$stubs/$tool.disabled"
    PATH="$stubs" expect 1 "required command not found on PATH: $tool" -- audit "$audited"
    [[ ! -s "$log" ]] || fail "missing $tool allowed audit side effects"
    mv "$stubs/$tool.disabled" "$stubs/$tool"
    continue
  fi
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

# Help belonging to the launched command passes through the -- separator.
expect 0 "" -- fleet acme -- codex --help
exec_ends_with agent.devcontainer.profile=fleet codex --help
expect 0 "" -- audit "$audited" -- claude --help
exec_ends_with /usr/local/bin/wait-ready.sh claude --help

# Fleet launch, explicit and inferred org, custom command.
expect 0 "" -- fleet acme
called "devcontainer up --workspace-folder $org"
called "--id-label agent.devcontainer.profile=fleet | token=token-for-svc-main"
called "dotfiles=$dotfiles org=acme devc=$devc"
called "agent.devcontainer.profile=fleet zsh |"
not_called "colima start"
not_called "colima status"
not_called "--remove-existing-container"
# Fleet is pinned to the default VM whatever the ambient Docker settings say.
called "docker info | $default_host ctx="
called "skip_update=0 $default_host ctx="
not_called "$audit_host"
DOCKER_HOST=unix:///elsewhere DOCKER_CONTEXT=colima-audit expect 0 "" -- fleet acme
not_called "elsewhere"
not_called "ctx=colima-audit"
not_called "claude-profile="
[[ -f "$HOME/.cache/agent-devcontainer/fleet/devcontainer.json" ]] || fail "fleet config not staged"
# Both profiles keep the shared hardening; only fleet gets credentials.
for profile in fleet audit; do
  jq -e --arg p "$profile" '
    (.runArgs | index("--cap-drop=ALL")) != null
    and .containerEnv.AGENT_ENABLE_FIREWALL == "1"
    and (.mounts | any(contains("-" + $p + "-claude-")))
    and (.mounts | index("source=devc-${localWorkspaceFolderBasename}-" + $p + "-bashhistory-${devcontainerId},target=/commandhistory,type=volume")) != null
    and (.mounts | any(contains("/workspace/.git,type=bind,readonly"))) == ($p == "audit")
    and (.mounts | any(contains("ssh-auth.sock"))) == ($p == "fleet")
    and ((.mounts | index("source=/run/host-services/ssh-auth.sock,target=/run/host-services/ssh-auth.sock,type=bind")) != null) == ($p == "fleet")
    and (.containerEnv.CLAUDE_BYPASS_PERMISSIONS == "1") == ($p == "fleet")
    and (.containerEnv.SSH_AUTH_SOCK == "/run/host-services/ssh-auth.sock") == ($p == "fleet")
    and (.userEnvProbe == "none") == ($p == "audit")
    and (.remoteEnv.CLAUDE_CODE_OAUTH_TOKEN == "${localEnv:CLAUDE_CODE_OAUTH_TOKEN:}") == ($p == "fleet")
    and (.remoteEnv.CODEX_API_KEY == "${localEnv:CODEX_API_KEY:}") == ($p == "fleet")
  ' "$HOME/.cache/agent-devcontainer/$profile/devcontainer.json" >/dev/null ||
    fail "$profile config lost a shared or profile-specific setting"
done

CWD="$org/repo/sub" expect 0 "" -- fleet --alt -- claude --resume
called "devcontainer up --workspace-folder $org"
called "--id-label agent.devcontainer.profile=fleet-alt --id-label agent.devcontainer.claude-profile=alt"
called "claude --resume | token=token-for-svc-alt"
exec_ends_with sh -c 'cd -- "$1" && shift && exec "$@"' agent-shell /workspace/repo/sub claude --resume

# Default shells preserve the directory too; the org root needs no wrapper.
CWD="$org/repo" expect 0 "" -- fleet
exec_ends_with sh -c 'cd -- "$1" && shift && exec "$@"' agent-shell /workspace/repo zsh
CWD="$org" expect 0 "" -- fleet
exec_ends_with agent.devcontainer.profile=fleet zsh

# Explicitly selecting an org preserves context only when inside that org.
mkdir -p "$HOME/ghq/github.com/acme-other/repo"
CWD="$HOME/ghq/github.com/acme-other/repo" expect 0 "" -- fleet acme -- codex
exec_ends_with agent.devcontainer.profile=fleet codex

# Quoted paths, prompts and empty arguments are passed literally.
special='repo with spaces; $HOME'
mkdir -p "$org/$special"
prompt='keep $(touch unwanted) and "quotes" literal'
CWD="$org/$special" expect 0 "" -- fleet acme -- codex "$prompt" ''
exec_ends_with sh -c 'cd -- "$1" && shift && exec "$@"' agent-shell "/workspace/$special" codex "$prompt" ''

# Execute the emitted wrapper locally with a mapped directory: it changes cwd,
# preserves argument boundaries and propagates the command's exit status.
mapfile -d '' -t exec_args < "$exec_log"
wrapper="${exec_args[${#exec_args[@]} - 6]}"
rc=0
result=$(sh -c "$wrapper" agent-shell "$org/$special" bash -c 'pwd -P; printf "<%s>\n" "$@"; exit 7' _ "$prompt" '') || rc=$?
[[ "$rc" == 7 && "$result" == "$(cd "$org/$special" && pwd -P)"$'\n'"<$prompt>"$'\n<>' ]] \
  || fail "directory wrapper changed arguments or exit status"

expect 0 "" -- fleet acme --rebuild
called "--remove-existing-container"
LC_NUMERIC=de_DE.UTF-8 AGENT_TIMING=1 expect 0 "[agent timing] VM readiness:" -- fleet acme --no-update
called "skip_update=1"
has "[agent timing] workspace setup:"
has "[agent timing] container startup:"
[[ "$out" != *"token-for-"* ]] || fail "timing output exposed a credential"
AGENT_SKIP_UPDATE=1 expect 0 "" -- fleet acme
called "skip_update=0"

EXEC_RC=7 expect 7 "" -- fleet acme

# Stale detection: rebuild when the container's template label differs.
fleet_template="$(<"$devc/share/agent-devcontainer/fleet.fingerprint")"
DOCKER_PS=c1 DOCKER_DEVC="$fleet_template" CWD="$org" expect 0 "" -- fleet -p alt
not_called "--remove-existing-container"
DOCKER_PS=c1 DOCKER_DEVC=/nix/store/old-devc expect 0 "templates changed" -- fleet acme
called "--remove-existing-container"
DOCKER_PS=c1 expect 0 "templates changed" -- fleet acme
called "$dotfiles/config/git/id_ed25519.pub"
# A bound file the VM cannot read stops a rebuild with the container intact.
DOCKER_PS=c1 VM_BIND_RC=6 expect 1 "cannot read a file the container binds" -- fleet acme
not_called "devcontainer up"
DOCKER_PS=c1 DOCKER_DEVC="$fleet_template" VM_BIND_RC=6 expect 1 "the existing container is kept" -- fleet --rebuild acme
not_called "devcontainer up"
# Nothing is checked, or lost, when there is no container to replace.
VM_BIND_RC=6 expect 0 "" -- fleet acme

# Agents left running after the shell exits.
DOCKER_PS=c1 DOCKER_DEVC="$fleet_template" DOCKER_TOP="node /usr/local/bin/claude" expect 0 "agent stop acme" -- fleet acme
DOCKER_PS=c1 DOCKER_DEVC="$fleet_template" DOCKER_TOP="zsh" expect 0 "" -- fleet acme
[[ "$out" != *"agent stop"* ]] || fail "warned about agents with none running"

# Audit: no credentials or agent forwarding; defaults to the current directory.
CWD="$audited" expect 0 "" -- audit
called "devcontainer up --workspace-folder $audited"
called "/usr/local/bin/wait-ready.sh zsh | token=none dotfiles=$HOME/.cache/agent-devcontainer/audit/dotfiles org= "
# Audit attaches to the container its own launch created, never by label.
called "devcontainer exec --container-id cid123 "
not_called "security"
not_called "ssh-add"
# Its own VM: started without the SSH agent or the active context, and every
# docker and devcontainer call addressed to it, never to the fleet VM.
called "colima start --profile audit --activate=false --ssh-agent=false"
not_called "colima start --ssh-agent"
called "colima ssh --profile audit -- sh -c"
called "docker info | $audit_host ctx="
called "skip_update=0 $audit_host ctx="
not_called "$default_host"
CWD="$audited" UP_NO_ID=1 expect 1 "devcontainer up did not report its container" -- audit
not_called "devcontainer exec"
CWD="$audited" CONTAINER_GONE=1 expect 1 "another launch replaced this workspace's container" -- audit
not_called "devcontainer exec"
CWD="$audited" CONTAINER_RUNNING=false expect 1 "container stopped before it could be attached" -- audit
not_called "devcontainer exec"
CWD="$audited" INSPECT_ERROR=1 expect 1 "could not inspect this launch's container: Cannot connect" -- audit
not_called "devcontainer exec"
for file in config/git/gitconfig config/agents/CLAUDE.md; do
  [[ -s "$HOME/.cache/agent-devcontainer/audit/dotfiles/$file" ]] || fail "audit copy not staged: $file"
done
# Relaunching must not replace files a running container has bound.
staged="$HOME/.cache/agent-devcontainer/audit/dotfiles/config/git/gitconfig"
inode="$(stat -c %i "$staged")"
AUDIT_VM_STATUS=Running DOCKER_HOST=unix:///elsewhere DOCKER_CONTEXT=colima expect 0 "" -- audit "$audited" -- codex
[[ "$(stat -c %i "$staged")" == "$inode" ]] || fail "restaging replaced an unchanged bind source"
called "wait-ready.sh codex | token=none"
not_called "colima start"
not_called "elsewhere"
not_called "ctx=colima"
not_called "$default_host"
# Audit runs a pinned image: a VM without it builds the pinned derivation in a
# Nix container there, and a VM that has it builds nothing.
image_ref="$(sed -n 's/^declare -A AGENT_IMAGE_REF=(\[audit\]=\(.*\))$/\1/p' "$(realpath "$agent")")"
image_drv="$(sed -n 's/^declare -A AGENT_IMAGE_DRV=(\[audit\]=\(.*\))$/\1/p' "$(realpath "$agent")")"
[[ "$image_ref" == agent-audit:* && "$image_drv" == /nix/store/*.drv ]] || fail "no pinned audit image: $image_ref $image_drv"
grep -qF "\"image\": \"$image_ref\"" "$devc/share/agent-devcontainer/audit.devcontainer.json" \
  || fail "audit devcontainer.json does not run the pinned image"
if grep -qE '"(build|features)"' "$devc/share/agent-devcontainer/audit.devcontainer.json"; then
  fail "audit devcontainer.json still builds an image"
fi
rm -f "$HOME/.image-loaded"
export KEEP_REF="$image_ref"
AUDIT_VM_STATUS=Running expect 0 "Building the audit image in the audit VM" -- audit "$audited"
called "nix --extra-experimental-features nix-command copy --to file://"
called "compression=none $image_drv"
called "docker run --rm -i --log-driver none -v agent-nix:/nix nixos/nix@sha256:"
called "docker load | $audit_host"
called "docker image rm agent-audit:superseded"
not_called "docker image rm $image_ref"
called "devcontainer up"
called "docker rm probe"
AUDIT_VM_STATUS=Running expect 0 "" -- audit "$audited"
not_called "docker run"
# The launch lock is the kernel's: a second launch waits while one holds it,
# and a holder that dies releases it.
exec 8>"$HOME/.cache/agent-devcontainer/audit.flock"
python3 -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_EX)'
: >"$log"
(cd "$work" && AUDIT_VM_STATUS=Running "$agent" audit "$audited" >"$work/waiting.out" 2>&1) &
waiter=$!
# Released only once the second launch is seen waiting, however slow the runner.
for _ in $(seq 300); do
  grep -q "Waiting for another agent audit launch" "$work/waiting.out" && break
  sleep 0.1
done
grep -q "Waiting for another agent audit launch" "$work/waiting.out" || fail "second launch did not wait for the lock"
not_called "devcontainer up"
python3 -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_UN)'
wait "$waiter" || fail "launch failed after the lock was released: $(cat "$work/waiting.out")"
called "devcontainer up"
exec 8>&-
ln -sfn /dev/null "$HOME/.cache/agent-devcontainer/audit.flock"
AUDIT_VM_STATUS=Running expect 1 "refusing symlinked lock file" -- audit "$audited"
rm -f "$HOME/.cache/agent-devcontainer/audit.flock"
not_called "nix "
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running IMAGE_BUILD_RC=1 expect 1 "could not build the audit image" -- audit "$audited"
not_called "devcontainer up"
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running IMAGE_UNPACK_FAIL=1 expect 1 "cannot start a container in the audit VM" -- audit "$audited"
not_called "docker image rm $image_ref"
not_called "devcontainer up"
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running NIX_COPY_RC=1 expect 1 "could not build the audit image" -- audit "$audited"
not_called "docker load"
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running VM_FREE_KB=10485760 expect 1 "the audit VM has 10 GiB free and the audit image build needs 30" -- audit "$audited"
called "nix-store --gc"
not_called "nix --extra-experimental-features"
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running VM_FREE_KB=unreadable expect 1 "could not read the audit VM's free disk" -- audit "$audited"
not_called "nix --extra-experimental-features"
not_called "devcontainer up"
rm -f "$HOME/.image-loaded"
AUDIT_VM_STATUS=Running IMAGE_LOAD_NOOP=1 expect 1 "did not produce $image_ref" -- audit "$audited"
not_called "devcontainer up"
# Fleet still builds its Dockerfile.
expect 0 "" -- fleet acme
not_called "docker run"
AUDIT_VM_STATUS=Stopped COLIMA_START_RC=1 expect 1 "could not start the audit Colima VM" -- audit "$audited"
not_called "devcontainer up"
# A VM that shares trusted paths, or one with no managed config, is refused.
AUDIT_VM_STATUS=Running AUDIT_LEAK=1 expect 1 "the audit VM can see trusted checkouts" -- audit "$audited"
not_called "devcontainer up"
# So is one whose host mounts are wider, or more writable, than the allowlist.
AUDIT_VM_STATUS=Running AUDIT_EXTRA_MOUNT=1 expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "devcontainer up"
AUDIT_VM_STATUS=Running AUDIT_CACHE_MODE=rw expect 1 "host mounts differ from its managed colima.yaml" -- audit "$audited"
not_called "devcontainer up"
AUDIT_VM_STATUS=Running COLIMA_SSH_RC=255 expect 1 "" -- audit "$audited"
not_called "devcontainer up"
rm "$HOME/.colima/audit/colima.yaml"
expect 1 "audit colima config missing" -- audit "$audited"
not_called "colima start"
not_called "devcontainer up"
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
called "docker stop c1 | $audit_host"
DOCKER_PS=c1 AUDIT_VM_STATUS=Running expect 0 "stopped 1" -- stop acme
not_called "$audit_host"
DOCKER_PS=c1 VM_STATUS=Stopped AUDIT_VM_STATUS=Running expect 0 "stopped 1" -- stop --all
called "docker stop c1 | $audit_host"
not_called "$default_host"
DOCKER_PS=c1 COLIMA_LIST_RC=1 expect 1 "could not query the default Colima VM" -- stop --all
not_called "docker stop"
DOCKER_PS=c1 AUDIT_VM_STATUS=Running DOCKER_DOWN=default expect 1 "could not list containers in the default VM" -- stop --all
called "docker stop c1 | $audit_host"
has "stopped 1"
expect 0 "no agent containers" -- stop acme

# Transport failures must not look like empty container lists or start a session.
DOCKER_PS_RC=1 expect 1 "could not list containers" -- stop --all
not_called "docker stop"
[[ "$out" != *"no agent containers"* ]] || fail "Docker failure reported as empty list"
DOCKER_PS_RC=1 expect 1 "could not list containers" -- ls
DOCKER_PS_RC=1 expect 1 "could not list containers" -- fleet acme
not_called "devcontainer up"
DOCKER_PS=c1 DOCKER_STOP_RC=1 expect 1 "could not stop containers" -- stop acme
DOCKER_INFO_RC=1 expect 1 "Docker daemon unreachable" -- fleet acme
not_called "ssh-add"
not_called "security"
not_called "devcontainer up"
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
