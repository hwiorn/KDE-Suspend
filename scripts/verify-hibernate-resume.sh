#!/usr/bin/env bash
# Verify hibernate/resume prerequisites (swap size, resume hook, kernel cmdline).
set -euo pipefail

ok=true
warn() { echo "WARN: $*"; }
fail() { echo "ERROR: $*"; ok=false; }
pass() { echo "OK:   $*"; }

mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
swap_kb=$(awk '/^SwapTotal:/{print $2}' /proc/meminfo)
mem_gib=$((mem_kb / 1024 / 1024))
swap_gib=$((swap_kb / 1024 / 1024))

echo "==> Memory: ${mem_gib} GiB RAM, ${swap_gib} GiB swap"
if (( swap_kb < mem_kb )); then
    fail "swap smaller than RAM — hibernate needs swap >= RAM (${swap_gib}G < ${mem_gib}G)"
else
    pass "swap >= RAM"
fi

cmdline=$(cat /proc/cmdline)
if [[ "$cmdline" != *resume=* ]]; then
    fail "kernel cmdline missing resume= (set in /etc/default/grub, then grub-mkconfig)"
else
    pass "resume= present in cmdline"
fi

if [[ "$cmdline" != *resume_offset=* ]]; then
    warn "no resume_offset= in cmdline (required for swap-file hibernation on LUKS/Btrfs)"
else
    cmd_offset=$(sed -n 's/.*resume_offset=\([^ ]*\).*/\1/p' <<<"$cmdline")
    pass "resume_offset=${cmd_offset} in cmdline"
fi

if grep -q '^HOOKS=.*resume' /etc/mkinitcpio.conf 2>/dev/null \
    || compgen -G '/etc/mkinitcpio.conf.d/*.conf' >/dev/null 2>&1 \
       && grep -rh '^HOOKS=' /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/ 2>/dev/null | grep -q resume; then
    pass "mkinitcpio resume hook configured"
else
    fail "mkinitcpio missing resume hook — add 'resume' before filesystems in HOOKS, run mkinitcpio -P"
fi

# suspend-then-hibernate auto-transition: on Intel/s2idle (incl. Surface Pro 10)
# the legacy CMOS RTC alarm wakes the system at HibernateDelaySec but does NOT
# report the wake source, so systemd treats the timer wake as an external/user
# wake and resumes instead of hibernating (battery then drains in s2idle).
# rtc_cmos.use_acpi_alarm=1 makes the RTC use the ACPI alarm, which reports the
# wake correctly so STH actually hibernates after the delay.
acpi_alarm=$(cat /sys/module/rtc_cmos/parameters/use_acpi_alarm 2>/dev/null)
if [[ "$cmdline" == *rtc_cmos.use_acpi_alarm=1* || "$acpi_alarm" == "Y" ]]; then
    pass "rtc_cmos.use_acpi_alarm enabled (STH wakes->hibernate works)"
else
    fail "rtc_cmos.use_acpi_alarm not set — suspend-then-hibernate will wake at the"
    echo "      delay but NOT hibernate (battery drains). Add rtc_cmos.use_acpi_alarm=1"
    echo "      to /etc/kernel/cmdline, then: sudo mkinitcpio -P && reboot"
fi

swap_path=$(swapon --noheadings --raw 2>/dev/null | awk '{print $1; exit}')
if [[ -n "$swap_path" && -f "$swap_path" && -n "${cmd_offset:-}" ]]; then
    fstype=$(findmnt -no FSTYPE -T "$swap_path" 2>/dev/null || true)
    real_offset=""
    if [[ "$fstype" == btrfs ]] && command -v btrfs >/dev/null; then
        if real_offset=$(btrfs inspect-internal map-swapfile -r "$swap_path" 2>/dev/null); then
            pass "btrfs map-swapfile offset=$real_offset"
        else
            warn "run: sudo btrfs inspect-internal map-swapfile -r $swap_path"
        fi
        filefrag_offset=$(filefrag -v "$swap_path" 2>/dev/null | awk '$1=="0:" {gsub(/\.\./, "", $4); print $4; exit}' || true)
        if [[ -n "$filefrag_offset" && "$filefrag_offset" != "$real_offset" ]]; then
            warn "filefrag ($filefrag_offset) differs from btrfs map-swapfile — filefrag is WRONG on btrfs"
        fi
    elif command -v filefrag >/dev/null; then
        real_offset=$(filefrag -v "$swap_path" 2>/dev/null | awk '$1=="0:" {gsub(/\.\./, "", $4); print $4; exit}')
    fi
    if [[ -n "$real_offset" ]]; then
        if [[ "$real_offset" != "$cmd_offset" ]]; then
            fail "resume_offset mismatch: cmdline=${cmd_offset} expected=${real_offset}"
            echo "      Fix: sudo ./scripts/fix-btrfs-resume-offset.sh"
        else
            pass "resume_offset matches active swap ($swap_path)"
        fi
    fi
fi

if command -v busctl >/dev/null; then
    can=$(busctl call org.freedesktop.login1 /org/freedesktop/login1 \
        org.freedesktop.login1.Manager CanHibernate 2>/dev/null | awk '{print $2}' | tr -d '"')
    case "$can" in
        yes) pass "logind CanHibernate=yes" ;;
        na)
            fail "logind CanHibernate=na (resume device not matched to active swap)"
            echo "      Usually wrong resume_offset on btrfs — run fix-btrfs-resume-offset.sh"
            ;;
        *) warn "logind CanHibernate=$can" ;;
    esac
fi

if [[ "$ok" == true ]]; then
    echo ""
    echo "Hibernate/resume prerequisites look good."
    exit 0
fi
echo ""
echo "Fix the errors above, then: sudo mkinitcpio -P"
exit 1