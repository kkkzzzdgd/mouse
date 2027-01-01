#!/usr/bin/env bash
# Boots one simulator and waits until it is usable.
# Runners occasionally boot a simulator into a broken state ("Data Migration Failed"); erasing
# the device and booting again recovers it. Fails if the device still does not boot.
set -euo pipefail

udid="${1:?usage: boot_simulator.sh <udid>}"

for attempt in 1 2 3; do
  if xcrun simctl bootstatus "$udid" -b > /tmp/simulator-boot.log 2>&1; then
    echo "booted $udid on attempt $attempt"
    exit 0
  fi
  echo "::warning::simulator $udid failed to boot on attempt $attempt; erasing and retrying"
  tail -n 5 /tmp/simulator-boot.log || true
  xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true
  xcrun simctl erase "$udid" > /dev/null 2>&1 || true
done

echo "::error::simulator $udid did not boot after 3 attempts"
exit 1
