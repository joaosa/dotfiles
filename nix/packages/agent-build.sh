# shellcheck shell=sh
# Body of the builder container's shell (ensure_system in agent.sh):
# <system> <root> <drv> [<find tests excluding the roots in use>...], with the
# derivation's binary cache as a tar stream on stdin.
system="$1" root="$2" drv="$3"
shift 3
roots="${root%/*}"
cache="$(mktemp -d)" && list="$(mktemp)" && mkdir -p "$roots" && tar -x -C "$cache" || exit 1

# Drop the roots no container was created from and that are over an hour old.
# Each is set aside before its age is read, so one a launch renews meanwhile
# is a new file this never touches, and one renewed just before is put back.
# Aside is still under gcroots, where it keeps rooting its system; what an
# interrupted sweep left there goes back first, to be judged again. Builders
# run one at a time (ensure_system), so such a directory is never in use.

# settle <dir>: of what stayed set aside, a duplicate of a root recreated
# since goes; one that failed to move back keeps rooting its system there.
settle() {
  for kept in "$1"/*; do
    [ ! -L "$roots/${kept##*/}" ] || rm -f "$kept"
  done
  rmdir "$1" 2>/dev/null
}
for left in "$roots".sweep.*; do
  [ -d "$left" ] || continue
  find "$left" -mindepth 1 -exec mv -n {} "$roots/" \;
  settle "$left"
done
aside="$(mktemp -d "$roots.sweep.XXXXXX")" || exit 1
swept=""
find "$roots" -mindepth 1 -mmin +60 "$@" >"$list"
while read -r stale; do
  mv "$stale" "$aside/" 2>/dev/null || continue
  if [ -n "$(find "$aside/${stale##*/}" -mmin +60)" ]; then
    rm -f "$aside/${stale##*/}"
    swept=1
  else
    mv -n "$aside/${stale##*/}" "$roots/" 2>/dev/null
  fi
done <"$list"
settle "$aside"

nix --extra-experimental-features nix-command copy --no-check-sigs --from "file://$cache" "$drv" \
  && nix-store --realise --add-root "$root" "$drv" >/dev/null && test -e "$system/bin/init"
rc=$?
# Collected after the build, which reuses what the dropped systems shared
# with this one; after a failed one too, to make room.
[ -z "$swept" ] || nix-store --gc >/dev/null 2>&1
exit "$rc"
