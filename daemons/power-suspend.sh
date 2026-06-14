#!/usr/bin/env bash
# KDE Suspend - Power-aware auto-suspend daemon
# Triggers suspend-then-hibernate on battery. Three entry points:
#   - AC unplugged while lid already closed → suspend after grace period
#   - Lid closed while already on battery   → suspend immediately
#   - Idle on battery (screen DPMS-off, lid open) → suspend after IDLE_GRACE
# systemd suspend-then-hibernate owns the RTC timer: it arms the hibernate
# alarm on suspend and auto-cancels it if the user wakes early. We never
# touch the RTC directly.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

AC_GRACE="${KDE_SUSPEND_AC_GRACE:-10}"      # seconds to wait after AC unplug
IDLE_GRACE="${KDE_SUSPEND_IDLE_GRACE:-300}"  # seconds screen must stay DPMS-off (on battery) before idle-suspend (5 min)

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
        log "Suspend-then-hibernate ($trigger: AC offline + LID closed)"
        systemctl suspend-then-hibernate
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
    # systemd handles the 30-min hibernate timer and its cancellation.
    if ! is_ac_online && is_dpms_off && ! is_lid_closed && ! has_external_display; then
        now=$(date +%s)
        if (( screen_off_since == 0 )); then
            screen_off_since=$now
        elif (( now - screen_off_since >= IDLE_GRACE )); then
            log "Suspend-then-hibernate (idle: battery + screen off >= ${IDLE_GRACE}s)"
            systemctl suspend-then-hibernate
            screen_off_since=0   # reset after resume
        fi
    else
        screen_off_since=0
    fi

    sleep "$POLL_INTERVAL"
done
