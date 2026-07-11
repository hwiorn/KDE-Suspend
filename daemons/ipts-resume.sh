#!/usr/bin/env bash
# KDE Suspend - Surface touchscreen (Intel THC / QuickSPI) recovery after resume.
#
# On resume the THC touchscreen at $THC_PCI comes back wedged: the PCI function
# is alive but the THC can no longer talk to the digitizer, so the kernel logs
# "intel_quickspi ...: Write SET_REPORT command failed, ret = -110" and the
# device streams zero bytes on touch. A PCI reset + remove/rescan only
# RE-ENUMERATES the function — iptsd reconnects and re-creates its virtual
# devices, but no touch data flows, which looks recovered while being dead. The
# only thing that reliably clears the wedge is a full `intel_quickspi` module
# reload: it re-runs the THC firmware handshake and restores the stream.
# (This is the inverse of what an earlier version of this script assumed.)
#
# We run this IMMEDIATELY on resume (triggered from the system-sleep 'post' hook
# via systemd-run) so we do NOT waste ~10s waiting for the kernel's broken
# auto-resume to time out first.
set -u

THC_PCI="${KDE_SUSPEND_THC_PCI:-0000:00:10.0}"
MAX_TRIES="${KDE_SUSPEND_IPTS_TRIES:-5}"
DEV="/sys/bus/pci/devices/$THC_PCI"
MODULE="${KDE_SUSPEND_THC_MODULE:-intel_quickspi}"

# Settle delays. Overridable via env for quick tuning without reinstall; an
# optional /etc/kde-suspend-ipts.conf can also set these.
# S_AFTER_REMOVE: after `modprobe -r` (let the driver fully detach).
# S_AFTER_RESCAN: after `modprobe`   (let the THC re-enumerate before we poll).
# S_AFTER_IPTSD:  poll interval while waiting for the THC node / iptsd vdev.
# S_WEDGE_WAIT:   max seconds to wait for iptsd to publish its vdev after a
#                 restart before giving up on this attempt and retrying.
[ -r /etc/kde-suspend-ipts.conf ] && . /etc/kde-suspend-ipts.conf
S_AFTER_REMOVE="${KDE_SUSPEND_IPTS_S_REMOVE:-1}"
S_AFTER_RESCAN="${KDE_SUSPEND_IPTS_S_RESCAN:-1}"
S_AFTER_IPTSD="${KDE_SUSPEND_IPTS_S_IPTSD:-0.5}"
S_WEDGE_WAIT="${KDE_SUSPEND_IPTS_S_WEDGE:-7}"

log() { logger -t kde-suspend-ipts "$1"; echo "[kde-suspend-ipts] $1"; }

# Input-path signal. Once iptsd connects it creates a uinput device named
# "IPTSD Virtual Touchscreen <id>". NOTE: presence alone is not proof of
# recovery — iptsd creates it the moment it opens the hidraw, before any data
# flows. But if the device is wedged, iptsd's IPTS IOCTL times out after ~6s and
# iptsd exits, which DESTROYS this vdev; so "vdev still present a few seconds
# after restart" is a good liveness signal. Reading device/name never opens the
# hidraw, so it can't race the running daemon (the old iptsd-find-hidraw probe
# did, and always false-negatived once iptsd held the node open, making the loop
# tear down a recovery it had just achieved). runtime_status is NOT used as a
# signal: a healthy but idle THC autosuspends to 'suspended' and wakes on touch,
# so 'suspended' does not mean wedged.
IPTSD_VDEV_MATCH="${KDE_SUSPEND_IPTSD_VDEV:-IPTSD Virtual Touchscreen}"
iptsd_connected() {
    grep -qi "$IPTSD_VDEV_MATCH" /sys/class/input/event*/device/name 2>/dev/null
}

# The defining wedge symptom in the kernel log. A fresh occurrence after our
# reload means the THC still can't reach the digitizer.
wedge_count() { dmesg 2>/dev/null | grep -c 'SET_REPORT command failed'; }

if [[ ! -e "$DEV" ]] && ! modinfo "$MODULE" >/dev/null 2>&1; then
    log "THC device $THC_PCI absent and no $MODULE module — nothing to recover"
    exit 0
fi

base_wedge=$(wedge_count)
tries=0
while (( tries < MAX_TRIES )); do
    # Full module reload — the recovery proven to clear the SET_REPORT -110
    # wedge. rmmod detaches the PCI driver (destroying the HID/hidraw nodes and
    # stopping iptsd); modprobe re-probes it and re-runs the firmware handshake.
    modprobe -r "$MODULE" 2>/dev/null || true
    sleep "$S_AFTER_REMOVE"
    modprobe "$MODULE" 2>/dev/null || true
    sleep "$S_AFTER_RESCAN"

    # Wait for the THC to re-enumerate, then forbid runtime PM (best effort).
    for _ in $(seq 1 10); do [[ -e "$DEV" ]] && break; sleep "$S_AFTER_IPTSD"; done
    echo on > "$DEV/power/control" 2>/dev/null || true

    iptsd-systemd -- restart 2>/dev/null || true

    # Wait (breaking as soon as it appears) for iptsd to publish its virtual
    # touchscreen — i.e. the input path is up. Then confirm the reload did not
    # log a fresh SET_REPORT -110 (the defining wedge symptom). We do NOT watch
    # for the vdev to "persist": on a healthy device iptsd's own restart briefly
    # tears the vdev down, so a persistence poll false-negatives working touch.
    steps=$(awk -v w="$S_WEDGE_WAIT" -v i="$S_AFTER_IPTSD" 'BEGIN{printf "%d", (i>0? w/i : 14)}')
    (( steps < 1 )) && steps=1
    for _ in $(seq 1 "$steps"); do
        iptsd_connected && break
        sleep "$S_AFTER_IPTSD"
    done

    now_wedge=$(wedge_count)
    if iptsd_connected && (( now_wedge <= base_wedge )); then
        log "touchscreen recovered (try $((tries + 1)))"
        exit 0
    fi
    base_wedge=$now_wedge
    tries=$((tries + 1))
    log "touchscreen not ready (try $tries/$MAX_TRIES): vdev=$(iptsd_connected && echo yes || echo no) wedge_errs=$now_wedge status=$(cat "$DEV/power/runtime_status" 2>/dev/null || echo absent)"
done

log "touchscreen recovery FAILED after $MAX_TRIES tries"
exit 1
