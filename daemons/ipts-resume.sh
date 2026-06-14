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

# Settle delays between recovery steps. Reduced from the proven 1/1/2/2/1
# (≈4s to re-enumeration) to shave the recovery time; if touch fails to come
# back on the first try (watch for "not ready (try 2..)" in the journal),
# bump these back up. Overridable via env for quick tuning without reinstall.
# An optional /etc/kde-suspend-ipts.conf can also set these.
[ -r /etc/kde-suspend-ipts.conf ] && . /etc/kde-suspend-ipts.conf
S_AFTER_RESET="${KDE_SUSPEND_IPTS_S_RESET:-0.5}"   # was 1
S_AFTER_PWR1="${KDE_SUSPEND_IPTS_S_PWR1:-0.5}"     # was 1
S_AFTER_REMOVE="${KDE_SUSPEND_IPTS_S_REMOVE:-1}"   # was 2
S_AFTER_RESCAN="${KDE_SUSPEND_IPTS_S_RESCAN:-1}"   # was 2
S_AFTER_IPTSD="${KDE_SUSPEND_IPTS_S_IPTSD:-0.5}"   # was 1

log() { logger -t kde-suspend-ipts "$1"; echo "[kde-suspend-ipts] $1"; }

if [[ ! -e "$DEV" ]]; then
    log "THC device $THC_PCI not present — nothing to recover"
    exit 0
fi

tries=0
while (( tries < MAX_TRIES )); do
    echo 1  > "$DEV/reset"         2>/dev/null || true
    sleep "$S_AFTER_RESET"
    echo on > "$DEV/power/control" 2>/dev/null || true
    sleep "$S_AFTER_PWR1"
    echo 1  > "$DEV/remove"        2>/dev/null || true
    sleep "$S_AFTER_REMOVE"
    echo 1  > /sys/bus/pci/rescan  2>/dev/null || true
    sleep "$S_AFTER_RESCAN"
    echo on > "$DEV/power/control" 2>/dev/null || true
    iptsd-systemd -- restart 2>/dev/null || true
    sleep "$S_AFTER_IPTSD"

    if ! iptsd-find-hidraw 2>&1 | grep -q 'No devices found'; then
        log "touchscreen recovered (try $((tries + 1)))"
        exit 0
    fi
    tries=$((tries + 1))
    log "touchscreen not ready (try $tries/$MAX_TRIES)"
done

log "touchscreen recovery FAILED after $MAX_TRIES tries"
exit 1
