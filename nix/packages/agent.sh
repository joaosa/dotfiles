# shellcheck shell=bash
# Body of `agent`; agent.nix prepends the AGENT_* settings. Host tools come from the caller's PATH.

ORGS_ROOT="$HOME/$AGENT_ORGS_SUBDIR"
SIGNING_KEY="$HOME/.ssh/id_ed25519"
AGENT_SOCK=/run/host-services/ssh-auth.sock
AUDIT_ROOT="$HOME/sandbox/audit"
CODEX_SERVICE=codex-api-key
FLEET_USAGE="agent fleet [--rebuild] [--no-update] [--alt | -p <profile>] [<org>] [-- <cmd>...]"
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
  --no-update      Skip agent updates for this launch.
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
Use --no-update to skip updates once; AGENT_TIMING=1 prints startup phase times.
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
# later colima, docker and devcontainer call to one of them: colima start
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
  want="$(printf '%s\n' "$HOME/.cache/agent-devcontainer/audit ro" "$HOME/.claude-shared/skills ro" \
    "$AUDIT_ROOT rw" | LC_ALL=C sort)"
  [[ "$got" == "$want" ]]
}

preflight() {
  require_commands devcontainer colima docker "$@"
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

# put <src> <dst>: install a staged file, never through a symlink. An
# unchanged file keeps its inode: audit binds some into running containers.
put() {
  [[ ! -L "$2" ]] || { echo "refusing symlinked staged file: $2" >&2; return 1; }
  [[ -f "$2" ]] && cmp -s -- "$1" "$2" && return 0
  install -m0644 "$1" "$2"
}

# owned_dirs <path>...: create each directory, or require an owned real one.
owned_dirs() {
  local p
  for p in "$@"; do
    [[ ! -L "$p" ]] || { echo "refusing symlinked agent cache path: $p" >&2; return 1; }
    if [[ -e "$p" ]]; then
      [[ -d "$p" && -O "$p" ]] || { echo "agent cache path is not an owned directory: $p" >&2; return 1; }
    else
      # Another launch may create it first; what counts is what is there now.
      mkdir "$p" 2>/dev/null || [[ -d "$p" && -O "$p" && ! -L "$p" ]] \
        || { echo "could not create agent cache path: $p" >&2; return 1; }
    fi
  done
}

# Stage the trusted templates outside the checkout; prints the config path.
stage() {
  local profile="$1" cache="$HOME/.cache" file
  local dir="$cache/agent-devcontainer/$profile" share="$AGENT_DEVC/share/agent-devcontainer"
  owned_dirs "$cache" "${dir%/*}" "$dir" || return 1
  for file in "${AGENT_TEMPLATE_FILES[@]}"; do
    put "$share/$file" "$dir/$file" || return 1
  done
  put "$share/$profile.devcontainer.json" "$dir/devcontainer.json" || return 1
  if [[ "$profile" == audit ]]; then
    # The audit VM cannot see the dotfiles checkout, so its container binds
    # these store copies in place of DOTFILES_PATH.
    local dotfiles="$dir/dotfiles"
    owned_dirs "$dotfiles" "$dotfiles/config" "$dotfiles/config/git" "$dotfiles/config/agents" || return 1
    for file in config/git/gitconfig config/agents/CLAUDE.md; do
      put "$share/dotfiles/$file" "$dotfiles/$file" || return 1
    done
  fi
  printf '%s\n' "$dir/devcontainer.json"
}

AGENT_IMAGE_PROBE=""
release_image_probe() {
  [[ -z "$AGENT_IMAGE_PROBE" ]] || docker rm "$AGENT_IMAGE_PROBE" &>/dev/null || true
  AGENT_IMAGE_PROBE=""
}
# launch_lock <profile>: one launch at a time prepares a pinned-image profile,
# from checking its image to creating its container. Launchers from two
# system generations share the staged config path and prune each other's tags.
AGENT_LAUNCH_LOCK="" AGENT_EXEC_DIR=""
launch_lock() {
  [[ -z "$AGENT_LAUNCH_LOCK" ]] || return 0
  local lock="$HOME/.cache/agent-devcontainer/$1.flock"
  owned_dirs "$HOME/.cache" "${lock%/*}" || return 1
  [[ ! -L "$lock" ]] || { echo "refusing symlinked lock file: $lock" >&2; return 1; }
  # The kernel holds the lock on this descriptor: taken atomically, and
  # dropped when the launcher exits however it dies.
  # -I: never import from the working directory, which may be the checkout.
  exec 9>"$lock" || return 1
  python3 -I -c 'import fcntl, sys
try:
    fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    print(f"Waiting for another agent {sys.argv[1]} launch to finish starting.", file=sys.stderr)
    fcntl.flock(9, fcntl.LOCK_EX)' "$1" || return 1
  AGENT_LAUNCH_LOCK="$lock"
}
# Unlocks this launch's own descriptor only, so it is safe to repeat.
launch_unlock() {
  [[ -n "$AGENT_LAUNCH_LOCK" ]] || return 0
  python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_UN)' 2>/dev/null || true
  exec 9>&-
  AGENT_LAUNCH_LOCK=""
}
# Also on any early exit between verifying the image and starting the container.
trap 'release_image_probe; launch_unlock; [[ -z "$AGENT_EXEC_DIR" ]] || rm -rf "$AGENT_EXEC_DIR"' EXIT

# ensure_image <profile>: for a profile pinned to a Nix-built image, make sure
# the selected VM has it. The Mac only evaluated the image; a Nix container in
# the VM builds that exact derivation and streams the result into its Docker.
ensure_image() {
  local profile="$1" ref="${AGENT_IMAGE_REF[$1]:-}" drv cache err rc=0
  [[ -n "$ref" ]] || return 0
  # Superseded tags hold gigabytes. Every launch retries, since Docker keeps
  # one that still backs a container until that container is replaced.
  prune_images() {
    local old stamp now label
    now="$(date +%s)"
    # Probes an interrupted launch left behind go; a live launch's are
    # younger. The launch lock keeps any other build of this profile's
    # image out, so no tag is removed from under one. The second label is
    # a marker earlier launchers left.
    for label in agent.image-probe agent.image-build; do
      while read -r old stamp; do
        [[ "$stamp" =~ ^[0-9]+$ ]] || continue
        ((now - stamp <= 3600)) || docker rm "$old" &>/dev/null || true
      done < <(docker ps -a --no-trunc --filter "label=$label" --format "{{.ID}} {{.Label \"$label\"}}" 2>/dev/null)
    done
    while read -r old; do
      [[ "$old" == "$ref" ]] || docker image rm "$old" &>/dev/null || true
    done < <(docker image ls --format '{{.Repository}}:{{.Tag}}' "${ref%%:*}" 2>/dev/null)
  }
  # A load that ran out of disk still tags the image and exits 0; a container
  # created from it, here or by an earlier launch, proves every layer unpacked.
  # The probe stays until this launch has its own container, so no launch
  # pinned to another image can prune this one in between.
  usable() {
    [[ -z "$(docker ps -aq --filter "ancestor=$ref" --filter label=agent.devcontainer.devc 2>/dev/null)" ]] || return 0
    AGENT_IMAGE_PROBE="$(docker create --label "agent.image-probe=$(date +%s)" "$ref")" && return 0
    AGENT_IMAGE_PROBE=""
    echo "the $profile image $ref cannot start a container in the $VM VM (Docker's error is above);" \
      "free space there, or remove the tag to have it rebuilt" >&2
    return 1
  }
  if docker image inspect "$ref" &>/dev/null; then
    usable || return 1
    prune_images
    return 0
  fi
  prune_images
  # The load holds the image twice over, as layers and unpacked, beside the
  # one still in use; a VM created with a smaller disk needs a restart first.
  local free_kb
  builder_free() {
    free_kb="$(docker run --rm --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
      df -Pk /nix </dev/null | awk 'NR == 2 { print $4 }')"
    [[ "$free_kb" =~ ^[0-9]+$ ]] \
      || { echo "could not read the $VM VM's free disk through its builder container (Docker's error, if any, is above)" >&2; return 1; }
  }
  builder_free || return 1
  if ((free_kb < AGENT_IMAGE_FREE_KB)); then
    # Each build roots its image in the builder's store; what earlier
    # generations left besides that is reclaimed before giving up.
    docker run --rm --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
      nix-store --gc </dev/null &>/dev/null || true
    builder_free || return 1
  fi
  if ((free_kb < AGENT_IMAGE_FREE_KB)); then
    # Still short: the superseded image's own root goes too.
    docker run --rm --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
      sh -c 'rm -f "/nix/var/nix/gcroots/agent-$1" && nix-store --gc' _ "$profile" </dev/null &>/dev/null || true
    builder_free || return 1
  fi
  if ((free_kb < AGENT_IMAGE_FREE_KB)); then
    echo "the $VM VM has $((free_kb / 1048576)) GiB free and the $profile image build needs $((AGENT_IMAGE_FREE_KB / 1048576));" \
      "free space there, or apply a larger disk from its colima.yaml: colima stop --profile $VM, then launch again" >&2
    return 1
  fi
  drv="${AGENT_IMAGE_DRV[$profile]}"
  cache="$(mktemp -d)" || return 1
  echo "Building the $profile image in the $VM VM; the first build downloads its packages." >&2
  # The derivation and its build inputs travel as a binary cache: thousands
  # of small files, which a single export stream's argument list cannot carry.
  # No container log: Docker would also write the image stream to the VM's disk.
  if ! err="$(nix --extra-experimental-features nix-command copy --to "file://$cache?compression=none" "$drv" 2>&1)"; then
    tail -n 5 <<<"$err" >&2
    rc=1
  else
    # shellcheck disable=SC2016 # expanded inside the builder container
    tar -C "$cache" -c . \
      | docker run --rm -i --log-driver none -v agent-nix:/nix "$AGENT_NIX_IMAGE" \
        sh -c 'mkdir /tmp/drv && tar -x -C /tmp/drv \
          && nix --extra-experimental-features nix-command copy --no-check-sigs --from file:///tmp/drv "$1" \
          && out=$(nix-store --realise --add-root "/nix/var/nix/gcroots/agent-$2" "$1") \
          && exec "$out"' _ "$drv" "$profile" \
      | docker load >&2 || rc=$?
  fi
  rm -rf "$cache"
  if ((rc == 0)); then
    if ! docker image inspect "$ref" &>/dev/null; then
      echo "the $profile image build did not produce $ref" >&2
      rc=1
    else
      usable || rc=1
    fi
  else
    echo "could not build the $profile image in the $VM VM" >&2
  fi
  # The probe holds the image from here on.
  ((rc == 0)) || return 1
  prune_images
  timing "image build"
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

# launch <dir> <profile> <claude-profile> [<cmd>...]; REBUILD=1 recreates the container.
launch() {
  local dir="$1" profile="$2" claude_profile="$3"
  shift 3
  local -a cmd=("$@")
  ((${#cmd[@]})) || cmd=(zsh)
  # Fleet mounts the org at /workspace, but the caller may be in a repo or
  # subdirectory. Pass paths and command arguments separately, never as code.
  if [[ "$profile" == fleet ]]; then
    local cwd root
    cwd="$(pwd -P)"
    root="$(realpath -- "$dir")"
    if [[ "$cwd" == "$root/"* ]]; then
      # shellcheck disable=SC2016 # expanded inside the container, not on the host
      cmd=(sh -c 'cd -- "$1" && shift && exec "$@"' agent-shell "/workspace/${cwd#"$root/"}" "${cmd[@]}")
    fi
  fi
  local config exec_config identity listing template id="" built="" rc=0
  local -a identity_args up_args=() hidden=()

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
  # Image first: a build can take minutes, and the config staged after it is
  # then this launch's own even if a newer generation staged one meanwhile.
  [[ -z "${AGENT_IMAGE_REF[$profile]:-}" ]] || launch_lock "$profile" || return 1
  ensure_image "$profile" || return 1
  config="$(stage "$profile")" || return 1
  # The lock ends once the container exists; the session then attaches with
  # its own copy, whatever a later launch stages at the shared path.
  exec_config="$config"
  if [[ -n "$AGENT_LAUNCH_LOCK" ]]; then
    AGENT_EXEC_DIR="$(mktemp -d)" && AGENT_EXEC_DIR="$(realpath -- "$AGENT_EXEC_DIR")" || return 1
    cp -- "$config" "$AGENT_EXEC_DIR/devcontainer.json" || return 1
    exec_config="$AGENT_EXEC_DIR/devcontainer.json"
  fi

  # devcontainerId hashes the id-labels, so the account label isolates the volumes too.
  identity="$(identity_profile "$profile" "$claude_profile")"
  identity_args=(
    --id-label "devcontainer.local_folder=$dir"
    --id-label "agent.devcontainer.profile=$identity"
  )
  [[ "$identity" == "$profile" ]] \
    || identity_args+=(--id-label "agent.devcontainer.claude-profile=$claude_profile")

  listing=$(docker ps -a --filter "label=devcontainer.local_folder=$dir" \
    --filter "label=agent.devcontainer.profile=$identity" \
    --format '{{.ID}} {{.Label "agent.devcontainer.devc"}}') \
    || { echo "could not list containers; run agent doctor" >&2; return 1; }
  read -r id built <<<"$listing" || true
  # Per profile, so a new audit image does not rebuild fleet's containers.
  # A single-file bind keeps the file it was given: one replaced since, as
  # against edited in place, is a different file and needs a new container.
  template="$(<"$AGENT_DEVC/share/agent-devcontainer/$profile.fingerprint")" || return 1
  local bound="$AGENT_DOTFILES" source root unreadable binds
  local -a sources=()
  [[ "$profile" != audit ]] || bound="${config%/*}/dotfiles"
  root="$(realpath -- "$bound")" || return 1
  binds="$(jq -r '.mounts[]? | capture("source=\\$\\{localEnv:DOTFILES_PATH\\}(?<path>[^,]+),")? | .path' "$config")" \
    || { echo "could not read the staged container config: $config" >&2; return 1; }
  while read -r source; do
    [[ -n "$source" ]] || continue
    # Checked before anything is removed: Docker would refuse the bind
    # anyway, and the VM sees a link's target only inside the checkout.
    [[ -f "$bound$source" && -r "$bound$source" && "$(realpath -- "$bound$source")" == "$root/"* ]] \
      || { echo "not a readable file inside $bound, and the container binds it: $bound$source" >&2; return 1; }
    # The inode alone: a volume's device number can change across remounts.
    template+=":$(stat -L -c '%i' -- "$bound$source")" || return 1
    sources+=("$bound$source")
  done <<<"$binds"
  # Every profile binds some; none means the config was read mid-write.
  ((${#sources[@]} > 0)) || { echo "the staged container config lists no bound files: $config" >&2; return 1; }
  if [[ "${REBUILD:-0}" != 1 && -n "$id" && "$built" != "$template" ]]; then
    echo "Container templates changed since it was built; rebuilding (logins and history are kept, other container changes are not)." >&2
    REBUILD=1
  fi
  if [[ "${REBUILD:-0}" == 1 && -n "$id" ]]; then
    # The VM's view decides whether the replacement can be created at all.
    # shellcheck disable=SC2016
    unreadable="$(colima ssh --profile "$VM" -- sh -c \
      'for p; do [ -f "$p" ] && [ -r "$p" ] || { echo "$p"; exit 6; }; done' _ "${sources[@]}" 2>/dev/null)" \
      || { echo "the $VM VM cannot read a file the container binds${unreadable:+: $unreadable}; the existing container is kept" >&2; return 1; }
  fi
  [[ "${REBUILD:-0}" != 1 ]] || up_args+=(--remove-existing-container)
  timing "workspace setup"

  (
    export DOTFILES_PATH="$AGENT_DOTFILES" AGENT_DEVC AGENT_TEMPLATE="$template"
    AGENT_ORG="$(org_of "$dir")"
    export AGENT_ORG
    if [[ "$profile" == audit ]]; then
      export DOTFILES_PATH="${config%/*}/dotfiles"
      unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
      unset OPENAI_API_KEY CODEX_API_KEY AGENT_CLAUDE_PROFILE
    else
      export AGENT_CLAUDE_PROFILE="$claude_profile"
      # Anthropic API credentials outrank the OAuth token; keep the explicit account.
      unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
      export_secret CLAUDE_CODE_OAUTH_TOKEN "${AGENT_PROFILES[$claude_profile]}" "Claude ($claude_profile)"
      export_secret CODEX_API_KEY "$CODEX_SERVICE" Codex
    fi
    timing "credentials"

    cd "$dir" || exit 1
    local up_rc=0 up_out="" container=""
    if [[ "$exec_config" == "$config" ]]; then
      devcontainer up --workspace-folder "$dir" --config "$config" \
        "${identity_args[@]}" "${up_args[@]}" || up_rc=$?
    else
      # Under the lock, note which container this launch got: the labels
      # could name another launch's replacement by the time it attaches.
      up_out="$(devcontainer up --workspace-folder "$dir" --config "$config" \
        "${identity_args[@]}" "${up_args[@]}")" || up_rc=$?
      container="$(jq -r 'select(.outcome == "success") | .containerId // empty' <<<"$up_out" 2>/dev/null | tail -n 1)" || container=""
    fi
    release_image_probe
    launch_unlock
    ((up_rc == 0)) || { [[ -z "$up_out" ]] || echo "$up_out" >&2; exit 1; }
    [[ "$exec_config" == "$config" || -n "$container" ]] \
      || { echo "devcontainer up did not report its container; refusing to attach by label" >&2; exit 1; }
    timing "container startup"
    if [[ -n "$container" ]]; then
      [[ "$(docker inspect -f '{{.State.Running}}' "$container" 2>/dev/null)" == true ]] \
        || { echo "another launch replaced this workspace's container before it could be attached; run the command again" >&2; exit 1; }
      # Through the image's gate, in case the container was restarted since.
      devcontainer exec --container-id "$container" --workspace-folder "$dir" \
        --config "$exec_config" /usr/local/bin/wait-ready.sh "${cmd[@]}"
    else
      devcontainer exec --workspace-folder "$dir" --config "$exec_config" \
        "${identity_args[@]}" "${cmd[@]}"
    fi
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
    if docker top "$id" -eo args 2>/dev/null | grep -qE '(^|[ /])(claude|codex)( |$)'; then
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
  export AGENT_SKIP_UPDATE=0
  local claude_profile="$AGENT_DEFAULT_PROFILE" org="" dir rc=0
  local -a cmd=()
  while (($#)); do
    case "$1" in
      --rebuild) REBUILD=1 ;;
      --no-update) AGENT_SKIP_UPDATE=1 ;;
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

  timing "arguments"
  preflight ssh-add
  ssh-add --apple-load-keychain &>/dev/null || true
  ssh-add "$SIGNING_KEY" &>/dev/null || die "could not load signing key: $SIGNING_KEY"
  git_guard check "$org" "$dir" || true
  timing "signing and Git guard"
  launch "$dir" fleet "$claude_profile" "${cmd[@]}" || rc=$?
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
  require_commands devcontainer colima docker ${AGENT_IMAGE_REF[audit]:+nix}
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

  # The VM mounts the staged templates, so they must exist before it starts.
  # Locked from here: this staging is what launch later reads back.
  [[ -z "${AGENT_IMAGE_REF[audit]:-}" ]] || launch_lock audit || exit 1
  stage audit >/dev/null || exit 1
  preflight
  echo "Audit profile: no host AI/API credentials or SSH agent are forwarded." >&2
  echo "Use 'codex login --device-auth' or interactive Claude login inside this isolated container." >&2
  launch "$dir" audit "" "$@"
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

  check "devcontainer CLI installed" command -v devcontainer
  check "colima installed" command -v colima
  check "docker installed" command -v docker
  check "ssh-add installed" command -v ssh-add
  [[ -z "${AGENT_IMAGE_REF[*]}" ]] || check "nix installed" command -v nix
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
