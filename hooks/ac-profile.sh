#!/usr/bin/env bash
# KDE Suspend - AC/Battery power profile switcher
# Triggered by udev on power supply state changes. Runs as root.
#
# Settings (override in /etc/kde-suspend.conf):
#   PROFILE_AC      platform_profile on AC        (default: balanced)
#   PROFILE_BAT     platform_profile on battery    (default: low-power)
#   EPP_AC          Energy Performance Pref on AC  (default: balance_performance)
#   EPP_BAT         Energy Performance Pref on bat (default: balance_power)
#   MAX_PERF_AC     intel_pstate max_perf_pct on AC  (default: 100)
#   MAX_PERF_BAT    intel_pstate max_perf_pct on bat (default: 75)

[[ -f /etc/kde-suspend.conf ]] && source /etc/kde-suspend.conf

PROFILE_AC="${PROFILE_AC:-low-power}"
PROFILE_BAT="${PROFILE_BAT:-low-power}"
EPP_AC="${EPP_AC:-balance_performance}"
EPP_BAT="${EPP_BAT:-balance_power}"
MAX_PERF_AC="${MAX_PERF_AC:-75}"
MAX_PERF_BAT="${MAX_PERF_BAT:-60}"

PLATFORM_PROFILE=/sys/firmware/acpi/platform_profile

log() { logger -t "kde-suspend-profile" "$1"; }

set_platform_profile() {
    [[ -w "$PLATFORM_PROFILE" ]] && echo "$1" > "$PLATFORM_PROFILE"
}

set_epp() {
    for f in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
        [[ -w "$f" ]] && echo "$1" > "$f"
    done
}

set_max_perf() {
    local f=/sys/devices/system/cpu/intel_pstate/max_perf_pct
    [[ -w "$f" ]] && echo "$1" > "$f"
}

# POWER_SUPPLY_ONLINE is set by udev; fall back to sysfs read on manual run
if [[ -n "${POWER_SUPPLY_ONLINE:-}" ]]; then
    online="$POWER_SUPPLY_ONLINE"
else
    online=$(grep -rl "^Mains$" /sys/class/power_supply/*/type 2>/dev/null \
        | sed 's|/type$|/online|' | xargs cat 2>/dev/null | head -1)
fi

case "${online:-1}" in
    1)
        log "AC → profile=$PROFILE_AC epp=$EPP_AC max_perf=${MAX_PERF_AC}%"
        set_platform_profile "$PROFILE_AC"
        set_epp "$EPP_AC"
        set_max_perf "$MAX_PERF_AC"
        ;;
    0)
        log "Battery → profile=$PROFILE_BAT epp=$EPP_BAT max_perf=${MAX_PERF_BAT}%"
        set_platform_profile "$PROFILE_BAT"
        set_epp "$EPP_BAT"
        set_max_perf "$MAX_PERF_BAT"
        ;;
esac
