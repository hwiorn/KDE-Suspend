#!/usr/bin/env bash
# KDE Suspend - Platform profile → EPP + max_perf_pct sync daemon
# Polls platform_profile every N seconds. When it changes (e.g. via KDE Win+B),
# immediately applies the matching EPP and intel_pstate max_perf_pct.
# Also applies a lower CPU cap when the LID is closed to suppress fan noise.
# Must run as root (writes to /sys).

[[ -f /etc/kde-suspend.conf ]] && source /etc/kde-suspend.conf

PLATFORM_PROFILE=/sys/firmware/acpi/platform_profile
POLL_INTERVAL="${SYNC_POLL_INTERVAL:-5}"

# Profile → EPP mapping (overridable via /etc/kde-suspend.conf)
declare -A EPP_MAP=(
    ["performance"]="${SYNC_EPP_PERFORMANCE:-performance}"
    ["balanced-performance"]="${SYNC_EPP_BALANCED_PERF:-balance_performance}"
    ["balanced"]="${SYNC_EPP_BALANCED:-balance_performance}"
    ["low-power"]="${SYNC_EPP_LOW_POWER:-balance_power}"
)

# Profile → scaling_governor mapping (intel_pstate active mode: performance|powersave).
# IMPORTANT: with governor=performance the kernel ignores EPP entirely, so every
# profile except "performance" must use powersave for EPP-based saving to apply.
declare -A GOV_MAP=(
    ["performance"]="${SYNC_GOV_PERFORMANCE:-performance}"
    ["balanced-performance"]="${SYNC_GOV_BALANCED_PERF:-powersave}"
    ["balanced"]="${SYNC_GOV_BALANCED:-powersave}"
    ["low-power"]="${SYNC_GOV_LOW_POWER:-powersave}"
)

# Profile → intel_pstate max_perf_pct mapping
# low-power has separate AC / battery values
declare -A MAX_PERF_MAP=(
    ["performance"]="${SYNC_MAX_PERF_PERFORMANCE:-100}"
    ["balanced-performance"]="${SYNC_MAX_PERF_BALANCED_PERF:-100}"
    ["balanced"]="${SYNC_MAX_PERF_BALANCED:-100}"
    ["low-power-ac"]="${SYNC_MAX_PERF_LOW_POWER_AC:-100}"
    ["low-power-bat"]="${SYNC_MAX_PERF_LOW_POWER_BAT:-60}"
)

# LID-closed CPU cap — overrides profile limits to silence the fan
MAX_PERF_LID_AC="${MAX_PERF_LID_AC:-75}"
MAX_PERF_LID_BAT="${MAX_PERF_LID_BAT:-25}"

LID_STATE_FILE=/run/kde-suspend/lid-state

is_ac_online() {
    local online
    online=$(grep -rl "^Mains$" /sys/class/power_supply/*/type 2>/dev/null \
        | sed 's|/type$|/online|' | xargs cat 2>/dev/null | head -1)
    [[ "${online:-1}" == "1" ]]
}

is_lid_closed() {
    [[ "$(cat "$LID_STATE_FILE" 2>/dev/null)" == "closed" ]]
}

log() { logger -t "kde-suspend-profile-sync" "$1"; }

set_governor() {
    local gov=$1
    for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [[ -w "$f" ]] && echo "$gov" > "$f"
    done
}

set_epp() {
    local epp=$1
    for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
        [[ -w "$f" ]] && echo "$epp" > "$f"
    done
}

set_max_perf() {
    local pct=$1
    local f=/sys/devices/system/cpu/intel_pstate/max_perf_pct
    [[ -w "$f" ]] && echo "$pct" > "$f"
}

apply_for_profile() {
    local profile=$1
    local epp="${EPP_MAP[$profile]}"
    local gov="${GOV_MAP[$profile]}"
    local max_perf lid_note=""

    if is_lid_closed; then
        is_ac_online && max_perf="$MAX_PERF_LID_AC" || max_perf="$MAX_PERF_LID_BAT"
        lid_note=" [lid]"
    elif [[ "$profile" == "low-power" ]]; then
        is_ac_online \
            && max_perf="${MAX_PERF_MAP[low-power-ac]}" \
            || max_perf="${MAX_PERF_MAP[low-power-bat]}"
    else
        max_perf="${MAX_PERF_MAP[$profile]}"
    fi

    if [[ -z "$epp" || -z "$gov" || -z "$max_perf" ]]; then
        log "Unknown profile '$profile', skipping"
        return
    fi

    log "Profile → $profile${lid_note} (gov=$gov, epp=$epp, max_perf=${max_perf}%)"
    # Governor first: under governor=performance the kernel rejects EPP writes.
    set_governor "$gov"
    set_epp "$epp"
    set_max_perf "$max_perf"
}

init_lid_state() {
    mkdir -p /run/kde-suspend
    for f in /proc/acpi/button/lid/*/state; do
        if [[ "$(cat "$f" 2>/dev/null)" == *"closed"* ]]; then
            echo "closed" > "$LID_STATE_FILE"
            return
        fi
    done
    echo "open" > "$LID_STATE_FILE"
}

cleanup() {
    kill "$lid_watcher_pid" 2>/dev/null || true
    rm -f "$LID_STATE_FILE"
    exit 0
}
trap cleanup SIGTERM SIGINT

[[ -f "$PLATFORM_PROFILE" ]] || {
    log "ERROR: $PLATFORM_PROFILE not found"
    exit 1
}

init_lid_state

# Background: watch logind lid events → update state file and apply limit immediately on close
(
    gdbus monitor --system \
        --dest org.freedesktop.login1 \
        --object-path /org/freedesktop/login1 2>/dev/null |
    while read -r line; do
        if [[ "$line" == *"LidClosed"*"<true>"* ]]; then
            echo "closed" > "$LID_STATE_FILE"
            is_ac_online && pct="$MAX_PERF_LID_AC" || pct="$MAX_PERF_LID_BAT"
            set_max_perf "$pct"
            log "LID closed → max_perf=${pct}%"
        elif [[ "$line" == *"LidClosed"*"<false>"* ]]; then
            echo "open" > "$LID_STATE_FILE"
            # Main loop restores profile limits on next poll
        fi
    done
) &
lid_watcher_pid=$!

last_profile=$(cat "$PLATFORM_PROFILE")
apply_for_profile "$last_profile"
log "Started (current: $last_profile, lid: $(cat "$LID_STATE_FILE"), poll: ${POLL_INTERVAL}s)"

last_lid_state=$(cat "$LID_STATE_FILE")

while true; do
    sleep "$POLL_INTERVAL"

    # Detect lid open → restore profile limits
    cur_lid=$(cat "$LID_STATE_FILE" 2>/dev/null)
    if [[ "$cur_lid" != "$last_lid_state" ]]; then
        last_lid_state="$cur_lid"
        if [[ "$cur_lid" == "open" ]]; then
            log "LID opened → restoring profile limits"
            apply_for_profile "$last_profile"
        fi
    fi

    # Detect platform_profile change
    profile=$(cat "$PLATFORM_PROFILE" 2>/dev/null) || continue
    if [[ "$profile" != "$last_profile" ]]; then
        apply_for_profile "$profile"
        last_profile="$profile"
    fi
done
