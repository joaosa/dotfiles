#!/bin/sh
# wait-ready.sh <command>...: run a command once the root entrypoint has
# signalled, for this start of the container, that the home is linked and the
# firewall is settled. Installed root-owned in the Nix-built image, whose
# profile mounts the signal's directory as a tmpfs.
i=0
until [ -e /run/agent-devcontainer/ready ]; do
  i=$((i + 1))
  if [ "$i" -ge 900 ]; then
    echo "the container entrypoint did not signal readiness; see its docker logs" >&2
    exit 1
  fi
  /bin/sleep 0.2
done
exec "$@"
