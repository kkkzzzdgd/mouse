#!/usr/bin/env bash
# Prints the name of the newest available iOS simulator of the given family ("iPhone" or "iPad").
# Runner images change their device list often, so CI never hard-codes a simulator name.
set -euo pipefail

family="${1:?usage: pick_simulator.sh <iPhone|iPad>}"

xcrun simctl list devices available --json | python3 - "$family" <<'PY'
import json
import re
import sys

family = sys.argv[1]
devices = json.load(sys.stdin)["devices"]


def runtime_key(runtime):
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    return tuple(int(part) for part in match.groups()) if match else (0, 0)


best = None
for runtime, entries in devices.items():
    if "iOS" not in runtime:
        continue
    for entry in entries:
        name = entry["name"]
        if not name.startswith(family):
            continue
        candidate = (runtime_key(runtime), name)
        if best is None or candidate > best:
            best = candidate

if best is None:
    sys.exit(f"no available {family} simulator on this runner")
print(best[1])
PY
