# shellcheck shell=sh
# Body of the builder container's shell (ensure_system in agent.sh):
# <system> <root> <drv> [<find tests excluding the roots in use>...], with the
# derivation's binary cache as a tar stream on stdin.
system="$1" root="$2" drv="$3"
shift 3
roots="${root%/*}"
state="${roots%/*/*}"
cache="$(mktemp -d)" && mkdir -p "$roots" && tar -x -C "$cache" || exit 1

# Drop the roots no container was created from and that are over an hour old.
# Each is set aside before its age is read, so one a launch renews meanwhile
# is a new file this never touches, and one renewed just before is put back.
find "$state" -maxdepth 1 -name 'agent-sweep.*' -mmin +60 -exec rm -rf {} +
aside="$(mktemp -d "$state/agent-sweep.XXXXXX")" || exit 1
swept=""
find "$roots" -mindepth 1 -mmin +60 "$@" >"$aside.list"
while read -r stale; do
  mv "$stale" "$aside/" 2>/dev/null || continue
  if [ -n "$(find "$aside/${stale##*/}" -mmin +60)" ]; then
    swept=1
  else
    mv -n "$aside/${stale##*/}" "$roots/"
  fi
done <"$aside.list"
rm -rf "$aside" "$aside.list"

nix --extra-experimental-features nix-command copy --no-check-sigs --from "file://$cache" "$drv" \
  && nix-store --realise --add-root "$root" "$drv" >/dev/null && test -e "$system/bin/init"
rc=$?
# Collected after the build, which reuses what the dropped systems shared
# with this one; after a failed one too, to make room.
[ -z "$swept" ] || nix-store --gc >/dev/null 2>&1
exit "$rc"
