#!/usr/bin/env bash
# KDE Suspend - Power-aware auto-suspend daemon
# Triggers suspend-then-hibernate when AC is unplugged AND lid is closed.
# Works in both directions:
#   - AC unplugged while lid already closed → suspend after grace period
#   - Lid closed while already on battery   → suspend immediately

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

AC_GRACE="${KDE_SUSPEND_AC_GRACE:-10}"   # seconds to wait after AC unplug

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

# Main loop: poll AC state, act on unplug transitions
last_ac=$(cat "$AC_FILE" 2>/dev/null || echo 1)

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
    sleep "$POLL_INTERVAL"
done
