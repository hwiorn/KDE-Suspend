#!/usr/bin/env bash
# KDE Suspend - Power-aware auto-suspend daemon
# Triggers suspend-then-hibernate on battery. Three entry points:
#   - AC unplugged while lid already closed → suspend after grace period
#   - Lid closed while already on battery   → suspend immediately
#   - Idle on battery (screen DPMS-off, lid open) → suspend after IDLE_GRACE
# systemd suspend-then-hibernate owns the RTC timer: it arms the hibernate
# alarm on suspend and auto-cancels it if the user wakes early. We never
# touch the RTC directly.
#
# LOW-BATTERY SAFETY GATE: suspend-then-hibernate holds the machine in s2idle
# for HibernateDelaySec (8h) before hibernating, and on this hardware systemd's
# battery-discharge estimator is broken (the battery exports energy_* only, no
# charge_now, so capacity rebounds while at rest → the pre/post-suspend delta
# underflows → "Failed to update battery discharge rate ... Numerical result
# out of range", and the stored rate is stuck at a bogus 1%/h). So STH is NOT
# battery-aware: it will sit in s2idle for the full 8h even from a near-empty
# battery and drain flat before the alarm fires. That is exactly what killed
# the machine on 2026-07-28 (entered s2idle at low battery, never woke, drained
# to 0 over 12 days). When the battery is at/below LOW_BATT_HIBERNATE we skip
# the s2idle window entirely and hibernate immediately.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

AC_GRACE="${KDE_SUSPEND_AC_GRACE:-10}"      # seconds to wait after AC unplug
IDLE_GRACE="${KDE_SUSPEND_IDLE_GRACE:-300}"  # seconds screen must stay DPMS-off (on battery) before idle-suspend (5 min)
LOW_BATT_HIBERNATE="${KDE_SUSPEND_LOW_BATT:-40}"  # battery % at/below which we hibernate directly instead of the 8h s2idle window

# Enter the correct sleep state for the current battery level. Above the low
# threshold: suspend-then-hibernate (fast resume for short absences, systemd's
# 8h RTC timer then hibernates). At/below it: hibernate immediately, skipping
# the s2idle window that would otherwise drain a low battery to death before
# the hibernate alarm fires (see LOW-BATTERY SAFETY GATE note above).
sleep_now() {
    local trigger="$1" cap
    cap=$(battery_capacity)
    if [[ -n "$cap" ]] && (( cap <= LOW_BATT_HIBERNATE )); then
        log "Hibernate ($trigger: battery ${cap}% <= ${LOW_BATT_HIBERNATE}% — skipping s2idle)"
        systemctl hibernate
    else
        log "Suspend-then-hibernate ($trigger: battery ${cap:-?}%)"
        systemctl suspend-then-hibernate
    fi
}

find_ac_online_file() {
    for ps in /sys/class/power_supply/*/; do
        [[ "$(cat "${ps}type" 2>/dev/null)" == "Mains" ]] && echo "${ps}online" && return
    done
}

is_ac_online() {
    [[ "$(cat "$AC_FILE" 2>/dev/null)" == "1" ]]
}

is_lid_closed() {
    local result
    result=$(gdbus call --system \
        --dest org.freedesktop.login1 \
        --object-path /org/freedesktop/login1 \
        --method org.freedesktop.DBus.Properties.Get \
        "org.freedesktop.login1.Manager" "LidClosed" 2>/dev/null) || return 1
    [[ "$result" == *"true"* ]]
}

maybe_suspend() {
    local trigger="$1"
    if ! is_ac_online && is_lid_closed; then
        sleep_now "$trigger: AC offline + LID closed"
    fi
}

AC_FILE=$(find_ac_online_file)
if [[ -z "$AC_FILE" ]]; then
    log "ERROR: No AC adapter (Mains type) found under /sys/class/power_supply/"
    exit 1
fi

log "power-suspend daemon started (AC: $AC_FILE, grace: ${AC_GRACE}s)"

# Background watcher: trigger suspend when lid closes while already on battery
gdbus monitor --system \
    --dest org.freedesktop.login1 \
    --object-path /org/freedesktop/login1 2>/dev/null |
while read -r line; do
    [[ "$line" == *"LidClosed"*"<true>"* ]] || continue
    maybe_suspend "lid-close"
done &
LID_MONITOR_PID=$!

cleanup() {
    kill "$LID_MONITOR_PID" 2>/dev/null || true
    exit 0
}
trap cleanup SIGTERM SIGINT

# Main loop: poll AC state (unplug transitions) + idle screen-off on battery
last_ac=$(cat "$AC_FILE" 2>/dev/null || echo 1)
screen_off_since=0   # epoch when DPMS-off began on battery; 0 = screen on / N/A

while true; do
    current_ac=$(cat "$AC_FILE" 2>/dev/null || echo 1)

    if [[ "$current_ac" != "$last_ac" && "$current_ac" == "0" ]]; then
        log "AC unplugged — waiting ${AC_GRACE}s before acting"
        sleep "$AC_GRACE"
        # Re-read: user may have re-plugged during grace period
        current_ac=$(cat "$AC_FILE" 2>/dev/null || echo 1)
        if [[ "$current_ac" == "0" ]]; then
            maybe_suspend "ac-unplug"
        else
            log "AC re-connected during grace period, skipping suspend"
        fi
    fi
    last_ac="$current_ac"

    # Idle-suspend: on battery, screen DPMS-off (idle blank), lid open, no
    # external display. After IDLE_GRACE of continuous screen-off → STH.
    # Any user activity turns the screen back on, which resets the timer
    # (no RTC has been armed yet, so nothing to cancel). Once suspended,
    # systemd handles the 8h hibernate timer and its cancellation.
    if ! is_ac_online && is_dpms_off && ! is_lid_closed && ! has_external_display; then
        now=$(date +%s)
        if (( screen_off_since == 0 )); then
            screen_off_since=$now
        elif (( now - screen_off_since >= IDLE_GRACE )); then
            sleep_now "idle: battery + screen off >= ${IDLE_GRACE}s"
            screen_off_since=0   # reset after resume
        fi
    else
        screen_off_since=0
    fi

    sleep "$POLL_INTERVAL"
done
