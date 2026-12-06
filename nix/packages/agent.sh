# shellcheck shell=bash
# Body of `agent`; agent.nix prepends the AGENT_* settings. Host tools come from the caller's PATH.

ORGS_ROOT="$HOME/$AGENT_ORGS_SUBDIR"
SIGNING_KEY="$HOME/.ssh/id_ed25519"
AGENT_SOCK=/run/host-services/ssh-auth.sock
AUDIT_ROOT="$HOME/sandbox/audit"
CODEX_SERVICE=codex-api-key
FLEET_USAGE="agent fleet [--rebuild] [--alt | -p <profile>] [<org>] [-- <cmd>...]"
TRUST_USAGE="agent trust [<org>]"
AUDIT_USAGE="agent audit [<repo-path-or-url>] [-- <cmd>...]"
LS_USAGE="agent ls"
STOP_USAGE="agent stop [<org> | --all]"
DOCTOR_USAGE="agent doctor"

die() {
  echo "$*" >&2
  exit 1
}

usage() {
  printf 'usage: %s\n' "$FLEET_USAGE"
  printf '       %s\n' "$TRUST_USAGE" "$AUDIT_USAGE" "$LS_USAGE" "$STOP_USAGE" "$DOCTOR_USAGE"
}

help() {
  case "${1:-}" in
    fleet)
      printf 'usage: %s\n\n' "$FLEET_USAGE"
      cat <<EOF
Open a trusted org's container, keeping your current repository/subdirectory.
The org is inferred from ~/$AGENT_ORGS_SUBDIR/<org> when omitted.
Without a command, open zsh. Pass agent arguments after --.

  --rebuild        Recreate the container; keep logins and history.
  --alt            Select the alt Claude account.
  -p, --profile    Select a Claude profile (default: $AGENT_DEFAULT_PROFILE).

Examples (run from a repository):
  agent fleet -- claude --resume
  agent fleet --alt -- claude --resume
  agent fleet -- codex resume --last
EOF
      ;;
    audit)
      printf 'usage: %s\n\n' "$AUDIT_USAGE"
      cat <<'EOF'
Open an isolated container for one repository; default to the current directory.
Audits run in their own VM, which shares only ~/sandbox/audit with the host.
A URL is cloned there; local targets must be Git checkouts under it.
Host AI/API credentials and the SSH agent are not forwarded; log in inside.
Without a command, open zsh. Pass agent arguments after --.

Example:
  agent audit https://github.com/org/repo -- codex
EOF
      ;;
    trust)
      printf 'usage: %s\n\n' "$TRUST_USAGE"
      printf '%s\n' "Accept Git hook/config changes you have reviewed for a trusted org." \
        "The org is inferred from the current directory when omitted."
      ;;
    ls)
      printf 'usage: %s\n\n' "$LS_USAGE"
      printf '%s\n' "List agent containers, including stopped ones."
      ;;
    stop)
      printf 'usage: %s\n\n' "$STOP_USAGE"
      printf '%s\n' "Stop an org's containers, or every agent container with --all." \
        "The org is inferred from the current directory when omitted."
      ;;
    doctor)
      printf 'usage: %s\n\n' "$DOCTOR_USAGE"
      printf '%s\n' "Check host tools, the VM, mounts, signing and optional keychain items." \
        "Reports problems without starting the VM or reading secret values."
      ;;
    "")
      usage
      cat <<'EOF'

fleet   Open a trusted org's container; keep your current directory within it.
audit   Open an isolated repo container in its own VM; takes a URL.
trust   Accept reviewed Git hook/config changes for an org.
ls      List agent containers, including stopped ones.
stop    Stop an org's containers, or every agent container with --all.
doctor  Check the VM, mounts, signing setup and optional keychain items.

Fleet, trust and stop infer the org from your current directory when omitted.
Fleet defaults to the main Claude account; --alt or -p selects another profile.
Use --rebuild to recreate a fleet container while keeping logins and history.
AGENT_TIMING=1 prints startup phase times.
Use agent help <command> or agent <command> --help for command-specific help.

Examples (run from a repository):
  agent fleet -- claude
  agent fleet --alt -- claude --resume
  agent fleet -- codex
  agent fleet -- codex resume
  agent fleet -- codex resume --last
  agent audit https://github.com/org/repo -- codex
EOF
      ;;
    *) die "unknown help command: $1"$'\n'"usage: agent help [fleet|audit|trust|ls|stop|doctor]" ;;
  esac
}

require_commands() {
  local tool
  for tool in "$@"; do
    command -v "$tool" &>/dev/null \
      || die "required command not found on PATH: $tool (install it or add it to PATH)"
  done
}

# Bash's clock avoids extra subprocesses. Only fixed labels and elapsed times
# are logged; never command arguments, directories, or credentials.
phase_started="${EPOCHREALTIME//[!0-9]/}"
timing() {
  local now="${EPOCHREALTIME//[!0-9]/}" elapsed
  elapsed=$((now - phase_started))
  if [[ "${AGENT_TIMING:-0}" == 1 ]]; then
    printf '[agent timing] %s: %d.%03ds\n' "$1" "$((elapsed / 1000000))" "$((elapsed / 1000 % 1000))" >&2
  fi
  phase_started="$now"
}

# Fleet runs in the default Colima VM, audit in its own. use_vm pins every
# later colima and docker call to one of them: colima start
# re-points the active Docker context, so the ambient one is never trusted.
VM=default
use_vm() {
  VM="$1"
  export DOCKER_HOST="unix://$HOME/.colima/$VM/docker.sock"
  unset DOCKER_CONTEXT
}

# list avoids status's extra VM probes. Other profiles must not change the
# selected VM's running state.
colima_vm() {
  colima list --json 2>/dev/null | jq -sce --arg vm "$VM" '[.[] | select(.name == $vm)] | if length == 1 then .[0] else empty end'
}

# The selected VM's status, or Absent. Fails when colima cannot be queried,
# so callers never mistake that for a stopped VM.
vm_status() {
  local json
  json="$(colima list --json 2>/dev/null)" || return 1
  jq -rse --arg vm "$VM" '[.[] | select(.name == $vm)]
    | if length == 0 then "Absent" elif length == 1 then .[0].status else error("duplicate") end' <<<"$json"
}

vm_running() {
  [[ "$(vm_status)" == Running ]]
}

# For commands that span both VMs: succeed for a running VM, fail for a
# stopped one, and die when its state is unknown.
vm_listable() {
  local status
  status="$(vm_status)" || die "could not query the $VM Colima VM; run agent doctor"
  [[ "$status" == Running ]]
}

# The audit VM must share exactly these host paths, in these modes. Compare
# what the VM reports, so one started from another config is caught; the
# Rosetta share is not a host path.
audit_mounts_ok() {
  local got want
  got="$(colima ssh --profile audit -- mount 2>/dev/null \
    | awk '$5 == "virtiofs" && $1 != "vz-rosetta" { print $3, substr($6, 2, 2) }' | LC_ALL=C sort)" || return 1
  want="$(printf '%s\n' "$HOME/.claude-shared/skills ro" "$AUDIT_ROOT rw" | LC_ALL=C sort)"
  [[ "$got" == "$want" ]]
}

preflight() {
  require_commands colima docker nix "$@"
  if ! vm_running; then
    if [[ "$VM" == audit ]]; then
      # Without its managed config colima would mount the whole home read-write.
      [[ -r "$HOME/.colima/audit/colima.yaml" ]] \
        || die "audit colima config missing: $HOME/.colima/audit/colima.yaml (run make switch)"
      # Never the SSH agent, and never the active Docker context.
      colima start --profile audit --activate=false --ssh-agent=false \
        || die "could not start the audit Colima VM; run agent doctor"
    else
      colima start --ssh-agent || die "could not start Colima; run agent doctor"
    fi
  fi
  docker info &>/dev/null || die "Docker daemon unreachable; check the Docker context and run agent doctor"
  timing "VM readiness"
}

# spec <profile> <filter>: a value from the profile's pinned system: its store
# path, the derivation that builds it, how a container of it is run, and the
# id of those that containers are labelled with.
spec() {
  jq -r --arg profile "$1" ".[\$profile] | $2" "$AGENT_SPEC"
}

# volume_id <labels-json>: the id the Dev Container CLI derived from a
# container's labels, which names the volumes holding its logins and history:
# the SHA-256 of the sorted labels as 52 base-32 digits.
volume_id() {
  local hex digits=0123456789abcdefghijklmnopqrstuv out="" i start n
  hex="$(jq -cS . <<<"$1" | tr -d '\n' | sha256sum | cut -c1-64)" || return 1
  for ((i = 64; i > 0; i -= 5)); do
    start=$((i > 5 ? i - 5 : 0))
    n=$((16#${hex:start:i-start}))
    for _ in 1 2 3 4; do
      out="${digits:n%32:1}$out"
      n=$((n / 32))
    done
  done
  printf '%s\n' "$out"
}

# root_system <system>: add or renew a system's collection root in the
# selected VM's store; fails when the store does not hold the system.
root_system() {
  # shellcheck disable=SC2016 # expanded inside the builder container
  docker run --rm --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
    sh -c 'test -e "$1/bin/init" && nix-store --realise --add-root "/nix/var/nix/gcroots/agent/${1##*/}" "$1"' \
    _ "$1" </dev/null &>/dev/null
}

# ensure_system <system> <drv>: make the selected VM's Nix store hold a pinned
# system. The Mac only evaluated it; a Nix container in the VM builds that
# exact derivation into the agent-nix volume, which only these builders
# write and agent containers mount read-only.
#
# Each system has a collection root there. A launch only adds or renews one;
# a build drops roots that no container was created from and that are over
# an hour old, so a system another launch just chose is not collected.
# A launch renews its root again once its container exists: if a build still
# collected the system in between, that fails and the next launch rebuilds.
ensure_system() {
  local system="$1" drv="$2" root="/nix/var/nix/gcroots/agent/${1##*/}" cache err used name rc=0
  local -a keep=()
  root_system "$system" && return 0

  echo "Building this system in the $VM VM; the first build downloads its packages." >&2
  used="$(docker ps -a --filter label=agent.devcontainer.system --format '{{.Label "agent.devcontainer.system"}}')" \
    || { echo "could not list containers; run agent doctor" >&2; return 1; }
  for name in $used; do keep+=(! -name "${name##*/}"); done
  cache="$(mktemp -d)" || return 1
  # The derivation and its build inputs travel as a binary cache: thousands
  # of small files, which a single export stream's argument list cannot carry.
  if ! err="$(nix --extra-experimental-features nix-command copy --to "file://$cache?compression=none" "$drv" 2>&1)"; then
    tail -n 5 <<<"$err" >&2
    rc=1
  else
    # shellcheck disable=SC2016 # expanded inside the builder container
    tar -C "$cache" -c . \
      | docker run --rm -i --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
        sh -c 'system="$1" root="$2" drv="$3"; shift 3
          mkdir -p "${root%/*}" /tmp/drv && tar -x -C /tmp/drv || exit 1
          # Age is read as each root is removed, so one renewed meanwhile stays.
          stale="$(find "${root%/*}" -mindepth 1 -mmin +60 "$@" -print -delete)"
          nix --extra-experimental-features nix-command copy --no-check-sigs --from file:///tmp/drv "$drv" \
            && nix-store --realise --add-root "$root" "$drv" >/dev/null && test -e "$system/bin/init"
          rc=$?
          # Collected after the build, which reuses what the dropped systems
          # shared with this one; after a failed one too, to make room.
          [ -z "$stale" ] || nix-store --gc >/dev/null 2>&1
          exit "$rc"' \
        _ "$system" "$root" "$drv" "${keep[@]}" >&2 || rc=$?
  fi
  rm -rf "$cache"
  ((rc == 0)) || {
    echo "could not build this system in the $VM VM (the error is above); if its disk is full, free space" \
      "there or apply a larger disk from its colima.yaml: colima stop --profile $VM, then launch again" >&2
    return 1
  }
  timing "system build"
}

# Export one keychain-held credential into the fleet container, or unset it and say so.
export_secret() {
  local var="$1" service="$2" agent="$3" secret
  secret=$(security find-generic-password -a "$USER" -s "$service" -w 2>/dev/null) || secret=""
  if [[ "${#secret}" -ge 20 ]]; then
    export "$var=$secret"
  else
    unset "$var"
    echo "$agent keychain secret missing or malformed ($service); use interactive login in the fleet container" >&2
  fi
}

# containers <label=value>...: ids of agent containers carrying every label.
containers() {
  local -a filters=(--filter label=agent.devcontainer.profile)
  local label
  for label in "$@"; do filters+=(--filter "label=$label"); done
  docker ps -aq "${filters[@]}"
}

# The default profile keeps the pre-multi-account label so its volumes survive.
identity_profile() {
  if [[ -n "${2:-}" && "$2" != "$AGENT_DEFAULT_PROFILE" ]]; then
    printf '%s\n' "$1-$2"
  else
    printf '%s\n' "$1"
  fi
}

# The org a path sits in under ORGS_ROOT, or nothing.
org_of() {
  local root rel
  root="$(realpath -m -- "$ORGS_ROOT")"
  rel="${1#"$root"/}"
  [[ "$rel" == "$1" ]] || printf '%s\n' "${rel%%/*}"
}

infer_org() {
  local org
  org="$(org_of "$(pwd -P)")"
  [[ -n "$org" ]] || die "no org given, and $PWD is not under ~/$AGENT_ORGS_SUBDIR/<org>"
  printf '%s\n' "$org"
}

fleet_dir() {
  local org="$1"
  [[ -n "$org" && "$org" != *[^A-Za-z0-9._-]* && "$org" != . && "$org" != .. ]] \
    || { echo "org must be one safe path component: $org" >&2; return 1; }
  [[ -d "$ORGS_ROOT/$org" && ! -L "$ORGS_ROOT/$org" ]] \
    || { echo "no safe org directory: $ORGS_ROOT/$org" >&2; return 1; }
  printf '%s\n' "$ORGS_ROOT/$org"
}

# Whether agents are at work in a container, by its process list: a stopped
# one has none, and 2 means the list could not be read.
agents_running() {
  local processes
  processes="$(docker top "$1" -eo args 2>/dev/null)" || {
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == false ]] && return 1
    return 2
  }
  grep -qE '(^|[ /])\.?(claude|codex)(-wrapped)?( |$)' <<<"$processes"
}

# launch <dir> <profile> <claude-profile> <workdir> [<cmd>...]: open a session
# in the workspace's container, creating it from the profile's pinned system
# when there is none or it is out of date. REBUILD=1 recreates it.
launch() {
  local dir="$1" profile="$2" claude_profile="$3" workdir="$4"
  shift 4
  local -a cmd=("$@")
  ((${#cmd[@]})) || cmd=(zsh)
  local identity listing system drv spec_id labels volumes var id="" state="" built="" built_id="" current=1 hold=0 rc=0
  local -a hidden=() run_args exec_args forward

  [[ "$dir" != *[,\"$'\n']* ]] \
    || { echo "workspace path has a character Docker's mount syntax cannot carry: $dir" >&2; return 1; }
  # A VM someone started without the managed audit config may share these.
  [[ "$profile" != audit ]] || hidden=("$ORGS_ROOT" "$HOME/.ssh" "$AGENT_SOCK")
  # One VM round-trip: Docker binds an unmounted source as an empty dir.
  # shellcheck disable=SC2016
  colima ssh --profile "$VM" -- sh -c 'test -d "$1" || exit 3; [ -z "$2" ] || test -S "$2" || exit 4
    shift 2; for p; do [ -z "$p" ] || [ ! -e "$p" ] || exit 5; done' _ \
    "$dir" "$([[ "$profile" == fleet ]] && echo "$AGENT_SOCK")" "${hidden[@]}" &>/dev/null || rc=$?
  case "$rc" in
    0) ;;
    4) { echo "colima has no SSH agent socket; run: colima stop && colima start --ssh-agent" >&2; return 1; } ;;
    5) { echo "the audit VM can see trusted checkouts, ~/.ssh or the SSH agent; stop it with: colima stop --profile audit" >&2; return 1; } ;;
    *) { echo "workspace not mounted in the $VM Colima VM (see its colima.yaml mounts): $dir" >&2; return 1; } ;;
  esac
  [[ "$profile" != audit ]] || audit_mounts_ok \
    || { echo "the audit VM's host mounts differ from its managed colima.yaml; stop it with: colima stop --profile audit" >&2; return 1; }

  read -r system drv spec_id < <(spec "$profile" '"\(.system) \(.drv) \(.id)"') && [[ "$system" == /nix/store/* ]] \
    || { echo "no pinned system for the $profile profile" >&2; return 1; }
  # The account label separates the volumes too: their id hashes the labels.
  identity="$(identity_profile "$profile" "$claude_profile")"
  labels="$(jq -cn --arg dir "$dir" --arg profile "$profile" --arg identity "$identity" --arg account "$claude_profile" \
    '{"devcontainer.local_folder": $dir, "agent.devcontainer.profile": $identity}
     + if $identity == $profile then {} else {"agent.devcontainer.claude-profile": $account} end')"
  volumes="$(volume_id "$labels")" || return 1

  listing=$(docker ps -a --filter "label=devcontainer.local_folder=$dir" \
    --filter "label=agent.devcontainer.profile=$identity" \
    --format '{{.ID}} {{.State}} {{.Label "agent.devcontainer.spec"}} {{.Label "agent.devcontainer.system"}}') \
    || { echo "could not list containers; run agent doctor" >&2; return 1; }
  # A container from before systems has neither label and reads as changed.
  read -r id state built_id built <<<"$listing" || true
  [[ -n "$id" && "${REBUILD:-0}" != 1 && "$built_id" == "$spec_id" ]] || current=0
  timing "workspace setup"

  # Every system update replaces containers, but not under agents at work:
  # they keep theirs, on the system it was created from, until they stop.
  held() {
    hold=0
    [[ -n "$id" && "${REBUILD:-0}" != 1 ]] || return 0
    agents_running "$id"
    case "$?" in
      1) return 0 ;;
      0) ;;
      *) { echo "could not tell whether agents are running in this workspace's container; run agent doctor" >&2; return 1; } ;;
    esac
    [[ "$built" == /nix/store/* ]] || {
      echo "Agents are running in this workspace's container, which predates this launcher and cannot be" \
        "attached; stop them (agent stop), then launch again." >&2
      return 1
    }
    hold=1
  }
  if ((!current)); then
    held || return 1
    # Built before anything is removed, so a failure leaves the old container;
    # checked again after, since a build can take minutes.
    ((hold)) || { ensure_system "$system" "$drv" && held; } || return 1
  fi
  if ((hold)); then
    echo "Agents are running in this workspace's container, so it stays on the system it was created from;" \
      "stop them and launch again to update it." >&2
    system="$built"
  elif ((!current)); then
    [[ -z "$id" || "${REBUILD:-0}" == 1 ]] \
      || echo "The container's system changed since it was created; replacing it (logins and history are kept, other container changes are not)." >&2
    # Empty: everything a container runs comes from the mounted store.
    docker image inspect agent-base:1 &>/dev/null \
      || tar -c -T /dev/null | docker import - agent-base:1 >/dev/null \
      || { echo "could not create the empty base image in the $VM VM" >&2; return 1; }
    # One pass, so a path that itself holds a placeholder stays literal.
    mapfile -d '' -t run_args < <(jq -j --arg profile "$profile" --argjson labels "$labels" \
      --arg WORKSPACE "$dir" --arg BASENAME "${dir##*/}" --arg ID "$volumes" --arg HOME "$HOME" \
      '(.[$profile].run[] | gsub("@(?<name>WORKSPACE|BASENAME|ID|HOME)@"; $ARGS.named[.name])),
        ($labels | to_entries[] | "--label=\(.key)=\(.value)")
       | . + "\u0000"' "$AGENT_SPEC")
    ((${#run_args[@]})) || { echo "could not read how to run the $profile profile" >&2; return 1; }
    [[ -z "$id" ]] || docker rm -f "$id" >/dev/null \
      || { echo "could not remove this workspace's old container; run agent doctor" >&2; return 1; }
    # The name is the workspace's own, so of two launches racing to create
    # its container Docker lets one win.
    id="$(docker run -d --name "agent-$identity-${volumes:0:12}" "${run_args[@]}" \
      --label "agent.devcontainer.spec=$spec_id" --label "agent.devcontainer.system=$system" \
      --label "agent.devcontainer.org=$(org_of "$dir")" agent-base:1)" \
      || { echo "could not create this workspace's container (Docker's error is above); if another launch just did, run the command again" >&2; return 1; }
    root_system "$system" || {
      docker rm -f "$id" &>/dev/null
      echo "the $VM VM's store lost this system while its container was created; run the command again" >&2
      return 1
    }
  elif [[ "$state" != running ]]; then
    docker start "$id" >/dev/null \
      || { echo "could not start this workspace's container; run agent doctor" >&2; return 1; }
  fi
  timing "container startup"

  # The session waits for the container's entrypoint, then runs the command
  # as the user. It receives only the variables its profile forwards.
  exec_args=(--interactive --user 1000:1000 --workdir "$workdir" --env "TZ=${TZ:-UTC}")
  [[ ! -t 0 ]] || exec_args+=(--tty)
  mapfile -t forward < <(spec "$profile" '.forward[]')
  for var in TERM COLORTERM AGENT_TIMING "${forward[@]}"; do
    [[ -z "$var" ]] || exec_args+=(--env "$var")
  done
  (
    unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
    unset OPENAI_API_KEY CODEX_API_KEY AGENT_CLAUDE_PROFILE
    if [[ "$profile" == fleet ]]; then
      export AGENT_CLAUDE_PROFILE="$claude_profile"
      export_secret CLAUDE_CODE_OAUTH_TOKEN "${AGENT_PROFILES[$claude_profile]}" "Claude ($claude_profile)"
      export_secret CODEX_API_KEY "$CODEX_SERVICE" Codex
    fi
    timing "credentials"
    exec docker exec "${exec_args[@]}" "$id" "$system/bin/session" "${cmd[@]}"
  )
}

# Fleet .git changes run under host Git; detect them before launch and on exit.
git_guard() {
  local action="$1" org="$2" dir="$3" rc=0
  "$AGENT_DEVC/libexec/devc-git-guard" "$action" "$dir" "$HOME/.local/state/agent-devcontainer/git-guard/$org.json" || rc=$?
  ((rc != 1)) || echo "If you made these changes yourself, accept them with: agent trust $org" >&2
  return "$rc"
}

# The exit check cannot see writes from agents that outlive the shell.
warn_running_agents() {
  local org="$1" dir="$2" identity="$3" id listing
  listing=$(containers "devcontainer.local_folder=$dir" "agent.devcontainer.profile=$identity") \
    || { echo "could not check for running agents; run agent doctor" >&2; return 0; }
  for id in $listing; do
    if agents_running "$id"; then
      echo "Agents are still running in the fleet container; .git changes they make after this check go unseen." >&2
      echo "Stop it with: agent stop $org" >&2
    fi
  done
}

cmd_trust() {
  (($# <= 1)) || die "usage: $TRUST_USAGE"
  local org="${1:-}" dir
  [[ -n "$org" ]] || org="$(infer_org)"
  dir="$(fleet_dir "$org")"
  git_guard accept "$org" "$dir"
}

# One trusted container per org: both agents, per-profile logins, gh auth and the signing agent.
cmd_fleet() {
  local claude_profile="$AGENT_DEFAULT_PROFILE" org="" dir cwd root workdir=/workspace rc=0
  local -a cmd=()
  while (($#)); do
    case "$1" in
      --rebuild) REBUILD=1 ;;
      --alt) claude_profile=alt ;;
      -p | --profile)
        (($# >= 2)) || die "usage: $FLEET_USAGE"
        claude_profile="$2"
        shift
        ;;
      --)
        shift
        cmd=("$@")
        break
        ;;
      -*) die "unknown agent fleet option: $1"$'\n'"usage: $FLEET_USAGE" ;;
      *)
        [[ -z "$org" ]] || die "usage: $FLEET_USAGE"
        org="$1"
        ;;
    esac
    shift
  done

  [[ -n "$claude_profile" && "$claude_profile" != *[^A-Za-z0-9_-]* ]] \
    || die "invalid Claude profile: $claude_profile"
  [[ -n "${AGENT_PROFILES[$claude_profile]:-}" ]] \
    || die "unknown Claude profile '$claude_profile' (use $(
      IFS='|'
      echo "${AGENT_PROFILE_NAMES[*]}"
    ))"
  [[ -n "$org" ]] || org="$(infer_org)"
  dir="$(fleet_dir "$org")"
  # The org is mounted at /workspace; a session starts where the caller is.
  cwd="$(pwd -P)"
  root="$(realpath -- "$dir")"
  [[ "$cwd" != "$root/"* ]] || workdir="/workspace/${cwd#"$root/"}"

  timing "arguments"
  preflight ssh-add
  ssh-add --apple-load-keychain &>/dev/null || true
  ssh-add "$SIGNING_KEY" &>/dev/null || die "could not load signing key: $SIGNING_KEY"
  git_guard check "$org" "$dir" || true
  timing "signing and Git guard"
  launch "$dir" fleet "$claude_profile" "$workdir" "${cmd[@]}" || rc=$?
  git_guard check "$org" "$dir" || true
  warn_running_agents "$org" "$dir" "$(identity_profile fleet "$claude_profile")"
  exit "$rc"
}

# Per-repository containers with no host credentials or SSH agent, in a VM
# that shares only AUDIT_ROOT with the host.
cmd_audit() {
  local target="." dir root
  use_vm audit
  if [[ $# -gt 0 && "$1" != -- ]]; then
    [[ "$1" != -* ]] || die "usage: $AUDIT_USAGE"
    target="$1"
    shift
  fi
  if (($#)); then
    [[ "$1" == -- ]] || die "usage: $AUDIT_USAGE"
    shift
  fi

  # Before a URL is cloned, so a missing tool costs no download.
  require_commands colima docker nix
  if [[ "$target" == *://* || "$target" == *@*:* ]]; then
    dir="$("$AGENT_DEVC/libexec/devc-audit-slug" --prepare "$HOME/sandbox/audit" "$target")"
  else
    # Check -L before realpath, which resolves symlinks.
    [[ ! -L "$target" ]] || die "refusing symlinked target: $target"
    dir="$(realpath -m -- "$target")"
    [[ -d "$dir" && ! -L "$dir" ]] || die "no safe directory: $dir"
    [[ ! -L "$AUDIT_ROOT" ]] || die "refusing symlinked audit root: $AUDIT_ROOT"
    root="$(realpath -m -- "$AUDIT_ROOT")"
    [[ "$dir" == "$root/"* ]] \
      || die "audit runs in its own VM, which shares only ~/sandbox/audit; not under it: $dir"$'\n'"Pass the repository URL instead: agent audit <url>"
    [[ -d "$dir/.git" ]] || die "not a git checkout (audit mounts .git read-only): $dir"
  fi

  preflight
  echo "Audit profile: no host AI/API credentials or SSH agent are forwarded." >&2
  echo "Use 'codex login --device-auth' or interactive Claude login inside this isolated container." >&2
  launch "$dir" audit "" /workspace "$@"
}

cmd_ls() {
  (($# == 0)) || die "usage: $LS_USAGE"
  require_commands colima docker
  local vm rc=0
  for vm in default audit; do
    use_vm "$vm"
    # Each VM is handled on its own, so a stopped or failing one never hides the other.
    vm_listable || { echo "$vm VM not running" >&2; continue; }
    [[ "$vm" == default ]] || echo "audit VM:"
    docker ps -a --filter label=agent.devcontainer.profile \
      --format 'table {{.ID}}\t{{.Label "agent.devcontainer.profile"}}\t{{.Label "agent.devcontainer.org"}}\t{{.Status}}\t{{.Label "devcontainer.local_folder"}}' \
      || { echo "could not list containers in the $vm VM; run agent doctor" >&2; rc=1; }
  done
  return "$rc"
}

cmd_stop() {
  (($# <= 1)) || die "usage: $STOP_USAGE"
  require_commands colima docker
  local listing vm total=0 rc=0
  # Orgs only have fleet containers; --all also covers a running audit VM.
  local -a ids=() filters=() vms=(default audit)
  if [[ "${1:-}" != --all ]]; then
    local org="${1:-}"
    [[ -n "$org" ]] || org="$(infer_org)"
    fleet_dir "$org" >/dev/null
    filters+=("agent.devcontainer.org=$org")
    vms=(default)
  fi
  for vm in "${vms[@]}"; do
    use_vm "$vm"
    vm_listable || continue
    listing=$(containers "${filters[@]}") \
      || { echo "could not list containers in the $vm VM; run agent doctor" >&2; rc=1; continue; }
    [[ -n "$listing" ]] || continue
    mapfile -t ids <<<"$listing"
    docker stop "${ids[@]}" >/dev/null \
      || { echo "could not stop containers in the $vm VM; run agent doctor" >&2; rc=1; continue; }
    total=$((total + ${#ids[@]}))
  done
  ((total == 0)) || echo "stopped $total container(s)" >&2
  ((rc == 0)) || exit 1
  ((total)) || echo "no agent containers to stop" >&2
}

# Value of a top-level `key: value` line in colima.yaml.
yaml_value() {
  sed -n "s/^$1:[[:space:]]*\([^#[:space:]]*\).*/\1/p" "$2" | head -n1
}

cmd_doctor() {
  (($# == 0)) || die "usage: $DOCTOR_USAGE"
  local failures=0 config="$HOME/.colima/default/colima.yaml"
  # report <status> <text>[|<fix>]: the fix is shown only on failure.
  report() {
    if (($1 == 0)); then
      echo "ok    ${2%%|*}"
    else
      if [[ "$2" == *"|"* ]]; then echo "FAIL  ${2%%|*} (${2#*|})"; else echo "FAIL  $2"; fi
      failures=$((failures + 1))
    fi
  }
  check() {
    local label="$1"
    shift
    if "$@" &>/dev/null; then report 0 "$label"; else report 1 "$label"; fi
  }
  same_generation() { [[ "$(readlink -f /run/current-system)" == "$(readlink -f /nix/var/nix/profiles/system)" ]]; }
  signing_key_loaded() {
    local fingerprint
    fingerprint="$(ssh-keygen -lf "$SIGNING_KEY.pub" | cut -d' ' -f2)"
    [[ -n "$fingerprint" ]] && ssh-add -l | grep -qF -- "$fingerprint"
  }
  vm_resources_match() {
    local cpus mem
    read -r cpus mem < <(jq -r '"\(.cpus) \(.memory / 1073741824)"' <<<"$1")
    [[ "$cpus" == "$(yaml_value cpu "$config")" && "$mem" == "$(yaml_value memory "$config")" ]]
  }
  # Negate the file test inside the VM, so a failed SSH connection is a failure.
  # shellcheck disable=SC2016
  vm_hides() { colima ssh --profile "$VM" -- sh -c 'test ! -e "$1"' _ "$1"; }

  check "colima installed" command -v colima
  check "docker installed" command -v docker
  check "ssh-add installed" command -v ssh-add
  check "nix installed" command -v nix
  check "Docker daemon reachable|check the Docker context and colima status" docker info
  [[ ! -e /run/current-system ]] \
    || check "latest system generation is active|rerun make switch" same_generation
  [[ -r "$config" ]] || report 1 "colima config readable: $config"

  local vm location mounts
  if ! vm_running || ! vm="$(colima_vm)"; then
    report 1 "colima VM running|colima start --ssh-agent"
  else
    report 0 "colima VM running"
    check "VM resources match colima.yaml|restart colima after changing them" vm_resources_match "$vm"
    if mounts="$(colima ssh --profile default -- mount 2>/dev/null | awk '$5 == "virtiofs" { print $3 }')"; then
      while read -r location; do
        location="${location/#\~/$HOME}"
        check "VM mounts $location|restart colima after changing mounts" grep -qxF -- "$location" <<<"$mounts"
      done < <(sed -n 's/^[[:space:]]*-[[:space:]]*location:[[:space:]]*//p' "$config" 2>/dev/null)
    else
      report 1 "VM mount list readable|check colima ssh connectivity"
    fi
    check "host ~/.ssh hidden from the VM|drop it from the colima.yaml mounts" vm_hides "$HOME/.ssh"
    check "SSH agent socket forwarded into the VM|colima stop && colima start --ssh-agent" colima ssh --profile default -- test -S "$AGENT_SOCK"
  fi

  # The audit VM starts on demand, so a stopped one is not a failure.
  [[ -r "$HOME/.colima/audit/colima.yaml" ]] \
    || report 1 "audit colima config readable: $HOME/.colima/audit/colima.yaml"
  use_vm audit
  local audit_status=""
  if ! audit_status="$(vm_status)"; then
    report 1 "audit VM state readable|check colima list"
  elif [[ "$audit_status" != Running ]]; then
    echo "skip  audit VM not running; agent audit starts it"
  else
    local fix="fix the audit colima.yaml, then colima stop --profile audit"
    check "audit Docker daemon reachable|colima status --profile audit" docker info
    check "audit VM shares only its allowed mounts|$fix" audit_mounts_ok
    check "org checkouts hidden from the audit VM|$fix" vm_hides "$ORGS_ROOT"
    check "host ~/.ssh hidden from the audit VM|$fix" vm_hides "$HOME/.ssh"
    check "no SSH agent socket in the audit VM|$fix" vm_hides "$AGENT_SOCK"
  fi
  use_vm default
  check "signing key loaded in ssh-agent|agent fleet loads it on launch" signing_key_loaded

  # Optional secrets, so only warn; without -w they are never read.
  local service
  for service in "${AGENT_PROFILES[@]}" "$CODEX_SERVICE"; do
    if security find-generic-password -a "$USER" -s "$service" &>/dev/null; then
      echo "ok    keychain item $service"
    else
      echo "warn  keychain item $service missing; that agent falls back to interactive login"
    fi
  done

  ((failures == 0)) || die "$failures check(s) failed"
}

use_vm default
subcommand="${1:-}"
shift $(($# > 0))
# Only a standalone help flag belongs to the launcher. Arguments after --
# (including --help for Claude or Codex) must reach the container unchanged.
case "$subcommand" in
  fleet | trust | audit | ls | stop | doctor)
    if (($# == 1)) && [[ "$1" == --help || "$1" == -h ]]; then
      help "$subcommand"
      exit 0
    fi
    ;;
esac
case "$subcommand" in
  help)
    (($# <= 1)) || die "usage: agent help [command]"
    help "${1:-}"
    ;;
  --help | -h)
    (($# == 0)) || die "usage: agent --help"
    help
    ;;
  fleet) cmd_fleet "$@" ;;
  trust) cmd_trust "$@" ;;
  audit) cmd_audit "$@" ;;
  ls) cmd_ls "$@" ;;
  stop) cmd_stop "$@" ;;
  doctor) cmd_doctor "$@" ;;
  *) usage >&2; exit 1 ;;
esac
