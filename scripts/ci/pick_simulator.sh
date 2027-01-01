#!/usr/bin/env bash
# Prints the UDID of the newest available iOS simulator of the given family ("iPhone" or "iPad").
# Runner images change their device list often, so CI never hard-codes a simulator; the UDID is
# used instead of the name because several devices can share a name across runtimes.
set -euo pipefail

family="${1:?usage: pick_simulator.sh <iPhone|iPad>}"

# simctl output goes through a file: `python3 - <<'PY'` already consumes stdin for the program.
devices_json="$(mktemp)"
trap 'rm -f "$devices_json"' EXIT
xcrun simctl list devices available --json > "$devices_json"

python3 - "$family" "$devices_json" <<'PY'
import json
import re
import sys

family, path = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as handle:
    devices = json.load(handle)["devices"]


def runtime_key(runtime):
    match = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)", runtime)
    return tuple(int(part) for part in match.groups()) if match else None


best = None
for runtime, entries in devices.items():
    key = runtime_key(runtime)
    if key is None:
        continue
    for entry in entries:
        name = entry["name"]
        if not name.startswith(family):
            continue
        candidate = (key, name, entry["udid"])
        if best is None or candidate > best:
            best = candidate

if best is None:
    sys.exit(f"no available {family} simulator on this runner")
print(best[2])
PY
