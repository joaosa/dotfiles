# shellcheck shell=bash disable=SC2016 # stub bodies expand when the stub runs
# Runs the two scripts that only ever execute inside a VM, against stub tools:
# the store builder and the container session.
# Usage: agent-scripts-test.sh <agent-build.sh> <session.sh>
set -euo pipefail

builder="$1" session="$2"
work="$(realpath "$(mktemp -d)")"
log="$work/calls.log"
stubs="$work/bin"
mkdir -p "$stubs"
fails=0
fail() {
  echo "FAIL: $*" >&2
  fails=$((fails + 1))
}
stub() {
  printf '#!%s\n%s\n' "$(command -v bash)" "$2" >"$stubs/$1"
  chmod +x "$stubs/$1"
}
calls() { tr '\n' ' ' <"$log"; }

# The builder. A root is a symlink; `old` backdates one past the sweep's hour.
stub nix 'echo "nix-copy" >>"$LOG"; exit "${COPY_RC:-0}"'
stub nix-store 'case "$1" in
  --gc) echo gc >>"$LOG"; [[ -z "${RENEWED:-}" ]] || [[ -L "$RENEWED" ]] || echo "gc ran without the renewed root" >>"$LOG" ;;
  *) echo realise >>"$LOG"; ln -sfn "$4" "$3" ;;
esac'
state="$work/nix/var/nix"
roots="$state/gcroots/agent"
system="$work/store/new-system"
mkdir -p "$system/bin"
touch "$system/bin/init"
old() {
  ln -sfn "$work/store/$1" "$roots/$1"
  touch -h -d '2 hours ago' "$roots/$1"
}
# build <want-rc> [<find tests>...]: run the builder over a fresh root directory.
build() {
  local want="$1" rc=0
  shift
  : >"$log"
  tar -c -T /dev/null | PATH="$stubs:$PATH" LOG="$log" sh -c "$(<"$builder")" _ \
    "$system" "$roots/new-system" /drv "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || fail "builder rc=$rc (want $want): $(calls)"
}
reset() {
  rm -rf "$state"
  mkdir -p "$roots"
}

# Nothing stale: built, rooted, and nothing collected.
reset
ln -s "$work/store/recent" "$roots/recent"
build 0
[[ "$(calls)" == "nix-copy realise " ]] || fail "plain build ran: $(calls)"
[[ -L "$roots/recent" && -L "$roots/new-system" ]] || fail "a plain build lost a root"

# A stale root goes, one a container was created from stays, and the store is
# collected only after the build.
reset
old dropped
old in-use
build 0 ! -name in-use
[[ "$(calls)" == "nix-copy realise gc " ]] || fail "sweeping build ran: $(calls)"
[[ ! -e "$roots/dropped" && ! -L "$roots/dropped" ]] || fail "a stale root survived"
[[ -L "$roots/in-use" ]] || fail "a root in use was dropped"
[[ -z "$(find "$state/gcroots" -maxdepth 1 -name 'agent.sweep.*')" ]] || fail "the sweep left its directory"

# A failed build still collects what it dropped, and reports the failure.
reset
old dropped
COPY_RC=7 build 7
[[ "$(calls)" == "nix-copy gc " ]] || fail "failed build ran: $(calls)"
reset
rm "$system/bin/init"
build 1
touch "$system/bin/init"

# A root renewed after it was listed as stale is put back, not dropped: find
# lists it, then the renewal lands before the builder sets it aside.
reset
old renewed
stub find 'out="$("$REAL_FIND" "$@")"; rc=$?
[[ "$*" != *"-mindepth 1"* || -z "$out" ]] || for root in $out; do ln -sfn "$(readlink "$root")" "$root"; done
printf "%s" "${out:+$out
}"; exit "$rc"'
REAL_FIND="$(command -v find)" RENEWED="$roots/renewed" build 0
rm "$stubs/find"
[[ -L "$roots/renewed" ]] || fail "a root renewed during the sweep was dropped"
[[ "$(calls)" == "nix-copy realise " ]] || fail "a renewed root still caused a collection: $(calls)"

# What an interrupted sweep had set aside is judged again: a renewed root
# returns, a stale one is dropped, and a set-aside root still roots its
# system, so the sweep's directory sits under gcroots.
reset
mkdir "$roots.sweep.left"
ln -s "$work/store/renewed" "$roots.sweep.left/renewed"
ln -s "$work/store/dropped" "$roots.sweep.left/dropped"
touch -h -d '2 hours ago' "$roots.sweep.left/dropped"
build 0
[[ -L "$roots/renewed" && ! -L "$roots/dropped" && ! -e "$roots.sweep.left" ]] || fail "an interrupted sweep was not recovered"
[[ "$(calls)" == "nix-copy realise gc " ]] || fail "recovering a sweep ran: $(calls)"

# A root both set aside and since recreated is not kept twice.
reset
mkdir "$roots.sweep.left"
ln -s "$work/store/twice" "$roots.sweep.left/twice"
ln -s "$work/store/twice" "$roots/twice"
build 0
[[ -L "$roots/twice" && ! -e "$roots.sweep.left" ]] || fail "a duplicate set-aside root was kept"

# A set-aside root that cannot be moved back keeps rooting its system.
reset
mkdir "$roots.sweep.left"
ln -s "$work/store/stuck" "$roots.sweep.left/stuck"
stub mv '[[ "$1" != -n ]] || exit 1; exec "$REAL_MV" "$@"'
REAL_MV="$(command -v mv)" build 0
rm "$stubs/mv"
[[ -L "$roots.sweep.left/stuck" ]] || fail "a root that could not be restored was deleted"

# Nor is one lost that was renewed during the sweep and cannot be put back.
reset
old renewed
stub find 'out="$("$REAL_FIND" "$@")"; rc=$?
[[ "$*" != *"-mmin +60 !"* || -z "$out" ]] || for root in $out; do ln -sfn "$(readlink "$root")" "$root"; done
printf "%s" "${out:+$out
}"; exit "$rc"'
stub mv '[[ "$1" != -n ]] || exit 1; exec "$REAL_MV" "$@"'
REAL_FIND="$(command -v find)" REAL_MV="$(command -v mv)" build 0 ! -name none
rm "$stubs/find" "$stubs/mv"
[[ -n "$(find "$state/gcroots" -path '*.sweep.*/renewed')" ]] || fail "a renewed root that could not be put back was deleted"
[[ "$(calls)" == "nix-copy realise " ]] || fail "an unrestored root still caused a collection: $(calls)"

# The session. Its two fixed container paths are pointed into the sandbox.
fake="$work/system"
home="$work/home"
mkdir -p "$fake/bin" "$fake/rootfs/bin" "$work/run"
sed -e "s|/run/agent-devcontainer|$work/run|" -e "s|/opt/post_install.py|$work/post_install.py|" "$session" >"$fake/bin/session"
{ grep -qF "$work/run/ready" "$fake/bin/session" && grep -qF "$work/post_install.py" "$fake/bin/session"; } \
  || fail "session.sh no longer names the paths this test redirects"
chmod +x "$fake/bin/session"
for tool in bash cat cut flock python3 sha256sum; do ln -s "$(command -v "$tool")" "$fake/rootfs/bin/$tool"; done
stubs="$fake/rootfs/bin"
stub sleep 'echo sleep >>"$LOG"'
stub codex 'echo "codex $* key=$(cat) cwd=$PWD" >>"$LOG"; exit "${CODEX_RC:-0}"'
printf 'import os\nopen(os.environ["LOG"], "a").write("setup cwd=" + os.getcwd() + "\\n")\n' >"$work/post_install.py"
printf 'export HOME=%q PATH=%q MARK=from-session-env\n' "$home" "$fake/rootfs/bin" >"$fake/session-env"
# session <want-rc> <cmd>...: one session in a clean environment, as docker exec gives it.
session() {
  local want="$1" rc=0
  shift
  out="$(cd "$work" && env -i LOG="$log" ${CODEX_API_KEY:+CODEX_API_KEY="$CODEX_API_KEY"} ${CODEX_RC:+CODEX_RC="$CODEX_RC"} \
    "$fake/bin/session" "$@" 2>&1)" || rc=$?
  [[ "$rc" == "$want" ]] || fail "session $* -> rc=$rc (want $want): $out"
}
fresh_home() {
  rm -rf "$home"
  mkdir -p "$home/.codex"
  : >"$log"
}

# Without the entrypoint's signal a session gives up, and runs nothing.
fresh_home
session 1 bash -c 'echo ran'
[[ "$out" == *"did not signal readiness"* && "$out" != *ran* ]] || fail "an unready container ran the command: $out"
[[ "$(grep -c sleep "$log")" == 899 ]] || fail "the readiness wait was not bounded"
touch "$work/run/ready"

# The command gets the profile's environment, its arguments intact and its
# exit status back; the home is set up once, from the home.
fresh_home
session 3 bash -c 'printf "%s|" "$MARK" "$@"; exit 3' _ 'two words' '$literal'
[[ "$out" == 'from-session-env|two words|$literal|' ]] || fail "session command saw: $out"
session 0 bash -c 'true'
[[ "$(cat "$log")" == "setup cwd=$home" ]] || fail "home setup ran: $(calls)"

# A Codex key is exchanged once, again when it changes, and a rejected one
# stops the session without being remembered.
fresh_home
CODEX_API_KEY=first session 0 bash -c 'true'
CODEX_API_KEY=first session 0 bash -c 'true'
[[ "$(grep -c '^codex' "$log")" == 1 ]] || fail "an unchanged Codex key was exchanged again: $(calls)"
grep -qxF "codex login --with-api-key key=first cwd=$home" "$log" || fail "Codex login was called as: $(calls)"
CODEX_API_KEY=second session 0 bash -c 'true'
[[ "$(grep -c '^codex' "$log")" == 2 ]] || fail "a changed Codex key was not exchanged"
before="$(cat "$home/.codex/.api-key-hash")"
CODEX_API_KEY=third CODEX_RC=1 session 1 bash -c 'echo ran'
[[ "$out" == *"Codex API key login failed"* && "$out" != *ran* ]] || fail "a rejected Codex key did not stop the session: $out"
[[ "$(cat "$home/.codex/.api-key-hash")" == "$before" ]] || fail "a rejected Codex key was remembered"

((fails == 0)) || exit 1
echo "agent script tests passed"
