#!/usr/bin/env bash
# KDE Suspend - Surface touchscreen (Intel THC / QuickSPI) recovery after resume.
#
# The THC touchscreen at PCI $THC_PCI frequently fails to re-enumerate after
# sleep/hibernate on Surface Pro 10 firmware. Reloading intel_quickspi/intel_thc
# alone is unreliable (verified: "module reload not work"); a PCI reset +
# remove/rescan reliably brings the device back. Runs asynchronously via
# kde-suspend-ipts-resume.service (so it never blocks resume completion).
#
# Consolidated from the standalone /usr/bin/ipts-reload.sh + ipts-resume.service
# and the module-reload system-sleep hook, which previously BOTH ran on resume
# and raced over the same device (cause of slow/flaky touch recovery).
set -u

THC_PCI="${KDE_SUSPEND_THC_PCI:-0000:00:10.0}"
MAX_TRIES="${KDE_SUSPEND_IPTS_TRIES:-5}"
DEV="/sys/bus/pci/devices/$THC_PCI"

log() { logger -t kde-suspend-ipts "$1"; echo "[kde-suspend-ipts] $1"; }

if [[ ! -e "$DEV" ]]; then
    log "THC device $THC_PCI not present — nothing to recover"
    exit 0
fi

tries=0
while (( tries <= MAX_TRIES )); do
    sleep 1
    echo 1  > "$DEV/reset"         2>/dev/null || true
    sleep 1
    echo on > "$DEV/power/control" 2>/dev/null || true
    sleep 1
    echo 1  > "$DEV/remove"        2>/dev/null || true
    sleep 2
    echo 1  > /sys/bus/pci/rescan  2>/dev/null || true
    sleep 2
    echo on > "$DEV/power/control" 2>/dev/null || true
    sleep 1
    iptsd-systemd -- restart 2>/dev/null || true

    if ! iptsd-find-hidraw 2>&1 | grep -q 'No devices found'; then
        log "touchscreen recovered (after $tries retr$([ "$tries" = 1 ] && echo y || echo ies))"
        exit 0
    fi
    tries=$((tries + 1))
    log "touchscreen not found yet (try $tries/$MAX_TRIES)"
done

log "touchscreen recovery FAILED after $MAX_TRIES tries"
exit 1
