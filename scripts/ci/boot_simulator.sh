#!/usr/bin/env bash
# Boots one simulator and waits until xcodebuild can actually see it.
# Runners occasionally boot a simulator into a broken state ("Data Migration Failed"): simctl
# still exits 0, but the device drops out of the available list and xcodebuild can no longer
# target it. Erasing the device and booting again recovers it.
set -euo pipefail

udid="${1:?usage: boot_simulator.sh <udid>}"

device_ready() {
  xcrun simctl list devices booted | grep -q "$1" && xcrun simctl list devices available | grep -q "$1"
}

for attempt in 1 2 3; do
  if xcrun simctl bootstatus "$udid" -b > /tmp/simulator-boot.log 2>&1 && device_ready "$udid"; then
    echo "booted $udid on attempt $attempt"
    exit 0
  fi
  echo "::warning::simulator $udid is not usable after boot (attempt $attempt); erasing and retrying"
  tail -n 5 /tmp/simulator-boot.log || true
  xcrun simctl shutdown "$udid" > /dev/null 2>&1 || true
  xcrun simctl erase "$udid" > /dev/null 2>&1 || true
done

echo "::error::simulator $udid did not become usable after 3 attempts"
exit 1
