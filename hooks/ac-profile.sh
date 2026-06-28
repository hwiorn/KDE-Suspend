#!/usr/bin/env bash
# KDE Suspend - AC/Battery power profile switcher
# Triggered by udev on power supply state changes. Runs as root.
#
# Settings (override in /etc/kde-suspend.conf):
#   PROFILE_AC          platform_profile on AC           (default: low-power)
#   PROFILE_BAT         platform_profile on battery      (default: low-power)
#   EPP_AC              Energy Performance Pref on AC    (default: balance_performance)
#   EPP_BAT             Energy Performance Pref on bat   (default: balance_power)
#   MAX_PERF_AC         intel_pstate max_perf_pct on AC  (default: 75)
#   MAX_PERF_BAT        intel_pstate max_perf_pct on bat (default: 60)
#   MAX_PERF_LID_AC     max_perf_pct when lid closed+AC  (default: 30)
#   MAX_PERF_LID_BAT    max_perf_pct when lid closed+bat (default: 25)
#   ASPM_AC             PCIe ASPM policy on AC           (default: default)
#   ASPM_BAT            PCIe ASPM policy on battery      (default: powersave)
#   NVME_PM_AC          NVMe PCI runtime PM on AC        (default: on)
#   NVME_PM_BAT         NVMe PCI runtime PM on battery   (default: auto)

[[ -f /etc/kde-suspend.conf ]] && source /etc/kde-suspend.conf

PROFILE_AC="${PROFILE_AC:-low-power}"
PROFILE_BAT="${PROFILE_BAT:-low-power}"
EPP_AC="${EPP_AC:-balance_performance}"
EPP_BAT="${EPP_BAT:-balance_power}"
MAX_PERF_AC="${MAX_PERF_AC:-100}"
MAX_PERF_BAT="${MAX_PERF_BAT:-60}"
MAX_PERF_LID_AC="${MAX_PERF_LID_AC:-75}"
MAX_PERF_LID_BAT="${MAX_PERF_LID_BAT:-25}"
# Battery-only platform tunables (small extra savings, restored on AC).
# ASPM 'default' = firmware default; NVMe 'auto' lets the SSD enter D3 when idle.
ASPM_AC="${ASPM_AC:-default}"
ASPM_BAT="${ASPM_BAT:-powersave}"
NVME_PM_AC="${NVME_PM_AC:-on}"
NVME_PM_BAT="${NVME_PM_BAT:-auto}"

PLATFORM_PROFILE=/sys/firmware/acpi/platform_profile
LID_STATE_FILE=/run/kde-suspend/lid-state

log() { logger -t "kde-suspend-profile" "$1"; }

set_platform_profile() {
    [[ -w "$PLATFORM_PROFILE" ]] && echo "$1" > "$PLATFORM_PROFILE"
}

set_governor() {
    for f in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [[ -w "$f" ]] && echo "$1" > "$f"
    done
}

# intel_pstate active mode only exposes performance|powersave. Anything but the
# "performance" profile must use powersave, otherwise the kernel ignores EPP.
governor_for() {
    [[ "$1" == "performance" ]] && echo performance || echo powersave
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

set_aspm() {
    local p=/sys/module/pcie_aspm/parameters/policy
    [[ -w "$p" ]] && echo "$1" > "$p" 2>/dev/null
}

# NVMe controllers (PCI class 0x0108xx) — toggle PCI runtime power management.
set_nvme_pm() {
    local mode=$1 d
    for d in /sys/bus/pci/devices/*; do
        [[ "$(cat "$d/class" 2>/dev/null)" == 0x0108* ]] || continue
        [[ -w "$d/power/control" ]] && echo "$mode" > "$d/power/control" 2>/dev/null
    done
}

is_lid_closed() {
    [[ "$(cat "$LID_STATE_FILE" 2>/dev/null)" == "closed" ]]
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
        gov=$(governor_for "$PROFILE_AC")
        set_aspm "$ASPM_AC"
        set_nvme_pm "$NVME_PM_AC"
        if is_lid_closed; then
            log "AC (lid closed) → profile=$PROFILE_AC gov=$gov epp=$EPP_AC max_perf=${MAX_PERF_LID_AC}%"
            set_platform_profile "$PROFILE_AC"
            set_governor "$gov"
            set_epp "$EPP_AC"
            set_max_perf "$MAX_PERF_LID_AC"
        else
            log "AC → profile=$PROFILE_AC gov=$gov epp=$EPP_AC max_perf=${MAX_PERF_AC}%"
            set_platform_profile "$PROFILE_AC"
            set_governor "$gov"
            set_epp "$EPP_AC"
            set_max_perf "$MAX_PERF_AC"
        fi
        ;;
    0)
        gov=$(governor_for "$PROFILE_BAT")
        set_aspm "$ASPM_BAT"
        set_nvme_pm "$NVME_PM_BAT"
        if is_lid_closed; then
            log "Battery (lid closed) → profile=$PROFILE_BAT gov=$gov epp=$EPP_BAT max_perf=${MAX_PERF_LID_BAT}%"
            set_platform_profile "$PROFILE_BAT"
            set_governor "$gov"
            set_epp "$EPP_BAT"
            set_max_perf "$MAX_PERF_LID_BAT"
        else
            log "Battery → profile=$PROFILE_BAT gov=$gov epp=$EPP_BAT max_perf=${MAX_PERF_BAT}%"
            set_platform_profile "$PROFILE_BAT"
            set_governor "$gov"
            set_epp "$EPP_BAT"
            set_max_perf "$MAX_PERF_BAT"
        fi
        ;;
esac
