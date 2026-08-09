#!/usr/bin/env bash
# KDE Suspend - Surface touchscreen (Intel THC / QuickSPI) recovery after resume.
#
# On resume the THC touchscreen at $THC_PCI comes back wedged: the PCI function
# is alive but the THC can no longer talk to the digitizer, so the kernel logs
# report-transfer failures and the device streams zero bytes on touch. A PCI
# reset + remove/rescan only RE-ENUMERATES the function — iptsd reconnects and
# re-creates its virtual devices, but no touch data flows, which looks recovered
# while being dead. The only thing that reliably clears the wedge is a full
# `intel_quickspi` module reload: it re-runs the THC firmware handshake and
# restores the stream.
#
# We run this IMMEDIATELY on resume (triggered from the system-sleep 'post' hook
# via systemd-run) so we do NOT waste ~10s waiting for the kernel's broken
# auto-resume to time out first. See KDE_SUSPEND_IPTS_S_PRE below if that turns
# out to be counterproductive.
#
# HOW WE DECIDE A TRY SUCCEEDED (this is the whole difficulty)
# ------------------------------------------------------------
# There is no positive "touch works" signal we can read without the user
# actually touching the screen: iptsd logs "Connected to device" and creates its
# virtual devices the moment it OPENS the hidraw, before any data flows, and a
# wedged THC returns zero bytes rather than an error. So a wedge only becomes
# visible ~6-9s later, when iptsd's IPTS ioctl times out and the daemon exits.
#
# Therefore we do not ask "is it up?" — we watch for it to FAIL for a window
# longer than that timeout, and treat survival as success:
#   * a THC report-transfer error in the kernel log  -> wedged, retry now
#   * the iptsd unit entering 'failed'               -> wedged, retry now
#   * neither, for S_HEALTH_WATCH seconds            -> genuinely recovered
# This costs nothing on the good path (touch is already live while we watch;
# only the script's verdict is delayed) and it detects the bad path in ~7s
# instead of ~14s, which is real dead-touch time saved before the next reload.
set -u

THC_PCI="${KDE_SUSPEND_THC_PCI:-0000:00:10.0}"
MAX_TRIES="${KDE_SUSPEND_IPTS_TRIES:-5}"
DEV="/sys/bus/pci/devices/$THC_PCI"
MODULE="${KDE_SUSPEND_THC_MODULE:-intel_quickspi}"

# Settle delays. Overridable via env for quick tuning without reinstall; an
# optional /etc/kde-suspend-ipts.conf can also set these.
# S_PRE:          wait before the FIRST reload, to let the THC's power/ACPI
#                 state settle after resume. Default 0 = reload immediately,
#                 the historical behaviour. Raise this to test whether the
#                 immediate reload is itself what makes try 1 fail (~56% of
#                 resumes need a second reload); see README.
# S_AFTER_REMOVE: after `modprobe -r` (let the driver fully detach).
# S_AFTER_RESCAN: after `modprobe`   (let the THC re-enumerate before we poll).
# S_POLL:         generic poll interval while waiting for sysfs nodes.
# S_HEALTH_WATCH: how long a fresh iptsd must survive before we call it
#                 recovered. MUST exceed iptsd's IPTS ioctl timeout (~6-9s
#                 observed) or a wedge slips through as success.
[ -r /etc/kde-suspend-ipts.conf ] && . /etc/kde-suspend-ipts.conf
S_PRE="${KDE_SUSPEND_IPTS_S_PRE:-0}"
S_AFTER_REMOVE="${KDE_SUSPEND_IPTS_S_REMOVE:-1}"
S_AFTER_RESCAN="${KDE_SUSPEND_IPTS_S_RESCAN:-1}"
S_POLL="${KDE_SUSPEND_IPTS_S_IPTSD:-0.5}"
S_HEALTH_WATCH="${KDE_SUSPEND_IPTS_S_HEALTH:-10}"

log() { logger -t kde-suspend-ipts "$1"; echo "[kde-suspend-ipts] $1"; }

# Kernel signatures of the wedge, i.e. the THC failing to move a HID report.
# Deliberately broader than the original 'SET_REPORT command failed': this
# driver reports the same fault as GET_REPORT failures, Set/Get Report response
# timeouts, and the underlying DMA timeouts, and which one you get varies per
# resume. Matching only one of them made the check a silent no-op.
# Benign-but-scary lines that occur on HEALTHY resumes too are excluded on
# purpose — 'Wrong input report length', 'Runtime PM usage count underflow',
# "Can't find wake GPIO resource" and the ACPI _RST argument warning all appear
# when touch comes back fine, so matching them would retry forever and tear
# down working touch. scripts/test-ipts-wedge-detect.sh pins both sets.
THC_WEDGE_RE='(SET_REPORT|GET_REPORT) command failed|(Set|Get) Report Response timeout|DMA (write|read) failed|timeout for waiting (Tx|Rx)DMA'

# Input-path signal. Once iptsd connects it creates a uinput device named
# "IPTSD Virtual Touchscreen <id>". Presence alone is NOT proof of recovery (see
# the header) — we use it only as a final sanity check after the health watch.
# Reading device/name never opens the hidraw, so it cannot race the running
# daemon. runtime_status is NOT used as a signal: a healthy but idle THC
# autosuspends to 'suspended' and wakes on touch.
IPTSD_VDEV_MATCH="${KDE_SUSPEND_IPTSD_VDEV:-IPTSD Virtual Touchscreen}"
iptsd_connected() {
    grep -qi "$IPTSD_VDEV_MATCH" /sys/class/input/event*/device/name 2>/dev/null
}

# The hidraw node currently owned by the THC, derived purely from sysfs.
# We do NOT use iptsd-find-hidraw / iptsd-systemd for this: those probe every
# hidraw with a GET_REPORT ioctl, which BLOCKS for ~6s per wedged device. That
# probe, not our sleeps, was most of the old script's cost per try (journal
# 2026-08-09: `iptsd-systemd -- restart` stalled 15:02:23->15:02:30 on exactly
# this). Reading sysfs also cannot race the running daemon.
thc_hidraw() {
    local h
    for h in "$DEV"/*/hidraw/hidraw*; do
        [ -e "$h" ] || continue
        echo "${h##*/}"
        return 0
    done
    return 1
}

# systemd instance for that node: /dev/hidraw0 -> iptsd@dev-hidraw0.service
iptsd_unit_for() { echo "iptsd@dev-$1.service"; }

# Every loaded iptsd instance, so we can stop stale daemons before yanking the
# module out from under them. Without this a pre-suspend iptsd keeps reading a
# dead node and spams ~50 I/O errors before giving up.
iptsd_units() {
    systemctl list-units --all --plain --no-legend 'iptsd@*.service' 2>/dev/null |
        awk '{print $1}'
}

# Journal cursor, so wedge detection is scoped to THIS try and can never see a
# previous try's errors. Taken while the module is unloaded, when nothing can
# emit a THC message at all.
kernel_cursor() {
    journalctl -k -n 1 -o export --no-pager 2>/dev/null |
        sed -n 's/^__CURSOR=//p' | head -n1
}

# 0 = a wedge signature appeared since $1.
wedge_since() {
    local cur="$1"
    if [ -n "$cur" ]; then
        journalctl -k --after-cursor "$cur" -o cat --no-pager 2>/dev/null
    else
        # No cursor (journal unavailable): fall back to a short time window.
        journalctl -k --since "-${S_HEALTH_WATCH}s" -o cat --no-pager 2>/dev/null
    fi | grep -Eq "$THC_WEDGE_RE"
}

# Watch a freshly started iptsd for long enough to out-wait its ioctl timeout.
# Returns 0 if it survives clean; sets FAIL_REASON otherwise.
FAIL_REASON=""
watch_health() {
    local unit="$1" cur="$2" steps i state
    steps=$(awk -v w="$S_HEALTH_WATCH" -v p="$S_POLL" 'BEGIN{printf "%d", (p>0 ? w/p : 20)}')
    [ "$steps" -lt 1 ] && steps=1

    for ((i = 0; i < steps; i++)); do
        if wedge_since "$cur"; then
            FAIL_REASON="thc report-transfer error in kernel log"
            return 1
        fi
        state=$(systemctl is-active "$unit" 2>/dev/null)
        # Only 'failed' is decisive: a restart legitimately passes through
        # inactive/activating, and the vdev briefly disappears with it.
        if [ "$state" = "failed" ]; then
            FAIL_REASON="$unit failed"
            return 1
        fi
        sleep "$S_POLL"
    done

    if [ "$(systemctl is-active "$unit" 2>/dev/null)" != "active" ]; then
        FAIL_REASON="$unit not active after ${S_HEALTH_WATCH}s"
        return 1
    fi
    if ! iptsd_connected; then
        FAIL_REASON="no iptsd virtual touchscreen"
        return 1
    fi
    return 0
}

# Sourced by scripts/test-ipts-wedge-detect.sh for the definitions above; stop
# here so the test can never drive real hardware.
[ "${KDE_SUSPEND_IPTS_LIB:-0}" = "1" ] && return 0

if [ ! -e "$DEV" ] && ! modinfo "$MODULE" >/dev/null 2>&1; then
    log "THC device $THC_PCI absent and no $MODULE module — nothing to recover"
    exit 0
fi

[ "$S_PRE" != "0" ] && sleep "$S_PRE"

tries=0
while ((tries < MAX_TRIES)); do
    tries=$((tries + 1))
    try_s=$SECONDS
    FAIL_REASON=""

    # Stop stale daemons first so nothing is mid-ioctl when the module goes.
    # reset-failed too: instances left over from a previous node number (e.g.
    # iptsd@dev-hidraw7 after the device came back as hidraw0) otherwise sit in
    # 'failed' forever and make `systemctl --failed` useless for spotting real
    # trouble. Our health watch only ever looks at the CURRENT node's unit, so
    # these leftovers cannot affect the verdict either way.
    for u in $(iptsd_units); do
        systemctl stop "$u" 2>/dev/null || true
        systemctl reset-failed "$u" 2>/dev/null || true
    done

    # Full module reload — the recovery proven to clear the wedge. rmmod
    # detaches the PCI driver (destroying the HID/hidraw nodes); modprobe
    # re-probes it and re-runs the firmware handshake.
    modprobe -r "$MODULE" 2>/dev/null || true
    sleep "$S_AFTER_REMOVE"

    # Module is out: nothing can emit a THC message, so this cursor cleanly
    # separates this try's kernel log from every earlier try's.
    cursor=$(kernel_cursor)

    modprobe "$MODULE" 2>/dev/null || true
    sleep "$S_AFTER_RESCAN"

    # Wait for the THC to re-enumerate, then forbid runtime PM (best effort).
    for _ in $(seq 1 10); do [ -e "$DEV" ] && break; sleep "$S_POLL"; done
    echo on > "$DEV/power/control" 2>/dev/null || true

    # Wait for the hidraw node the driver just created.
    hidraw=""
    for _ in $(seq 1 10); do
        hidraw=$(thc_hidraw) && [ -n "$hidraw" ] && break
        sleep "$S_POLL"
    done
    if [ -z "$hidraw" ]; then
        log "touchscreen not ready (try $tries/$MAX_TRIES): reason=no hidraw node after reload elapsed=$((SECONDS - try_s))s"
        continue
    fi

    # udev's SYSTEMD_WANTS usually starts iptsd on the fresh node already;
    # restarting it again only churns the virtual devices, so start on demand.
    unit=$(iptsd_unit_for "$hidraw")
    systemctl is-active --quiet "$unit" || systemctl start "$unit" 2>/dev/null || true

    if watch_health "$unit" "$cursor"; then
        log "touchscreen recovered (try $tries/$MAX_TRIES, pre=${S_PRE}s, ${SECONDS}s since resume) node=$hidraw"
        exit 0
    fi
    log "touchscreen not ready (try $tries/$MAX_TRIES): reason=$FAIL_REASON node=$hidraw elapsed=$((SECONDS - try_s))s"
done

log "touchscreen recovery FAILED after $MAX_TRIES tries (pre=${S_PRE}s, ${SECONDS}s since resume)"
exit 1
