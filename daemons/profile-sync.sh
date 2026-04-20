#!/usr/bin/env bash
# KDE Suspend - Platform profile → EPP + max_perf_pct sync daemon
# Polls platform_profile every second. When it changes (e.g. via KDE Win+B),
# immediately applies the matching EPP and intel_pstate max_perf_pct.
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

# Profile → intel_pstate max_perf_pct mapping
# low-power has separate AC / battery values
declare -A MAX_PERF_MAP=(
    ["performance"]="${SYNC_MAX_PERF_PERFORMANCE:-100}"
    ["balanced-performance"]="${SYNC_MAX_PERF_BALANCED_PERF:-100}"
    ["balanced"]="${SYNC_MAX_PERF_BALANCED:-100}"   # EPP hint만, 하드 캡 없음
    ["low-power-ac"]="${SYNC_MAX_PERF_LOW_POWER_AC:-75}"
    ["low-power-bat"]="${SYNC_MAX_PERF_LOW_POWER_BAT:-60}"
)

is_ac_online() {
    local online
    online=$(grep -rl "^Mains$" /sys/class/power_supply/*/type 2>/dev/null \
        | sed 's|/type$|/online|' | xargs cat 2>/dev/null | head -1)
    [[ "${online:-1}" == "1" ]]
}

log() { logger -t "kde-suspend-profile-sync" "$1"; }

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

    local max_perf
    if [[ "$profile" == "low-power" ]]; then
        is_ac_online \
            && max_perf="${MAX_PERF_MAP[low-power-ac]}" \
            || max_perf="${MAX_PERF_MAP[low-power-bat]}"
    else
        max_perf="${MAX_PERF_MAP[$profile]}"
    fi

    if [[ -z "$epp" || -z "$max_perf" ]]; then
        log "Unknown profile '$profile', skipping"
        return
    fi

    log "Profile → $profile (epp=$epp, max_perf=${max_perf}%)"
    set_epp "$epp"
    set_max_perf "$max_perf"
}

[[ -f "$PLATFORM_PROFILE" ]] || {
    log "ERROR: $PLATFORM_PROFILE not found"
    exit 1
}

# Apply immediately on start
last_profile=$(cat "$PLATFORM_PROFILE")
apply_for_profile "$last_profile"
log "Started (current: $last_profile, poll: ${POLL_INTERVAL}s)"

while true; do
    sleep "$POLL_INTERVAL"
    profile=$(cat "$PLATFORM_PROFILE" 2>/dev/null) || continue
    [[ "$profile" == "$last_profile" ]] && continue
    apply_for_profile "$profile"
    last_profile="$profile"
done
