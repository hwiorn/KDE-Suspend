#!/usr/bin/env bash
# KDE Suspend - Surface touchscreen (Intel THC / QuickSPI) recovery after resume.
#
# On resume the THC touchscreen at $THC_PCI comes back broken (intel_quickspi
# "DMA write failed, ret = -110"); module reload is unreliable on this firmware,
# a PCI reset + remove/rescan reliably re-enumerates it. We run this IMMEDIATELY
# on resume (triggered from the system-sleep 'post' hook via systemd-run) so we
# do NOT waste ~10s waiting for the kernel's broken auto-resume to time out
# first — that wait was the bulk of the old ~20s recovery delay.
#
# Sleep values match the empirically-proven standalone ipts-reload.sh; only the
# leading delay and the wait-for-failure were removed.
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
while (( tries < MAX_TRIES )); do
    echo 1  > "$DEV/reset"         2>/dev/null || true
    sleep 1
    echo on > "$DEV/power/control" 2>/dev/null || true
    sleep 1
    echo 1  > "$DEV/remove"        2>/dev/null || true
    sleep 2
    echo 1  > /sys/bus/pci/rescan  2>/dev/null || true
    sleep 2
    echo on > "$DEV/power/control" 2>/dev/null || true
    iptsd-systemd -- restart 2>/dev/null || true
    sleep 1

    if ! iptsd-find-hidraw 2>&1 | grep -q 'No devices found'; then
        log "touchscreen recovered (try $((tries + 1)))"
        exit 0
    fi
    tries=$((tries + 1))
    log "touchscreen not ready (try $tries/$MAX_TRIES)"
done

log "touchscreen recovery FAILED after $MAX_TRIES tries"
exit 1
