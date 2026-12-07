#!/usr/bin/env python3
"""Work out how `agent` runs one workspace's container from its pinned system.

Prints NUL-terminated fields: the system's store path, its derivation, the id
its containers are labelled with, the container's name, the number of
variables a session forwards, those names, then the `docker run` arguments.
"""

from __future__ import annotations

import hashlib
import json
import re
import sys

DIGITS = "0123456789abcdefghijklmnopqrstuv"
PLACEHOLDER = re.compile(r"@(WORKSPACE|BASENAME|ID|HOME)@")


def volume_id(labels: dict[str, str]) -> str:
    """The id the Dev Container CLI derived from a container's labels.

    It names the volumes holding logins and history, so it must not change:
    the SHA-256 of the sorted, compact labels as 52 base-32 digits.
    """
    text = json.dumps(labels, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    number = int.from_bytes(hashlib.sha256(text.encode()).digest(), "big")
    return "".join(DIGITS[number >> shift & 31] for shift in range(255, -1, -5))


def plan(
    spec: dict, profile: str, identity: str, account: str, folder: str, home: str, org: str
) -> list[str]:
    pinned = spec[profile]
    # The account label separates the volumes too: their id hashes the labels.
    labels = {"devcontainer.local_folder": folder, "agent.devcontainer.profile": identity}
    if identity != profile:
        labels["agent.devcontainer.claude-profile"] = account
    volumes = volume_id(labels)
    values = {
        "WORKSPACE": folder,
        "BASENAME": folder.rsplit("/", 1)[-1],
        "ID": volumes,
        "HOME": home,
    }
    labels |= {
        "agent.devcontainer.spec": pinned["id"],
        "agent.devcontainer.system": pinned["system"],
        "agent.devcontainer.org": org,
    }
    # One pass, so a path that itself holds a placeholder stays literal.
    run = [PLACEHOLDER.sub(lambda match: values[match[1]], arg) for arg in pinned["run"]]
    run += [f"--label={name}={value}" for name, value in labels.items()]
    forward = pinned["forward"]
    return [
        pinned["system"],
        pinned["drv"],
        pinned["id"],
        # The workspace's own name: of two launches racing to create its
        # container, Docker lets one win.
        f"agent-{identity}-{volumes[:12]}",
        str(len(forward)),
        *forward,
        *run,
    ]


def main() -> int:
    if len(sys.argv) != 8:
        print(
            "usage: devc-launch-plan SPEC PROFILE IDENTITY ACCOUNT WORKSPACE HOME ORG",
            file=sys.stderr,
        )
        return 2
    try:
        with open(sys.argv[1], encoding="utf-8") as file:
            fields = plan(json.load(file), *sys.argv[2:])
        output = "".join(field + "\0" for field in fields).encode()
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"no usable pinned system for the {sys.argv[2]} profile: {error!r}", file=sys.stderr)
        return 1
    # Bytes, so the caller's locale cannot re-encode the NUL-separated fields.
    sys.stdout.buffer.write(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
