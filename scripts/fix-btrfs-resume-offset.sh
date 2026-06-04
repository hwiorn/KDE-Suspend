#!/usr/bin/env bash
# Fix resume_offset for swap file on btrfs (filefrag is wrong on btrfs).
set -euo pipefail

SWAPFILE="${1:-/swap/swapfile}"
CMDLINE_FILE=/etc/kernel/cmdline
LUKS_DEV=/dev/mapper/luks-18a40284-f896-4cae-82ea-becb39248956

if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run as root: sudo $0 [$SWAPFILE]"
    exit 1
fi

if ! swapon --show | grep -qF "$SWAPFILE"; then
    echo "ERROR: $SWAPFILE is not active. Run: swapon $SWAPFILE"
    exit 1
fi

fstype=$(findmnt -no FSTYPE -T "$SWAPFILE")
if [[ "$fstype" != btrfs ]]; then
    echo "WARN: $SWAPFILE is on $fstype, not btrfs — using filefrag"
    offset=$(filefrag -v "$SWAPFILE" | awk '$1=="0:" {gsub(/\.\./, "", $4); print $4; exit}')
else
    echo "==> btrfs swap file: map-swapfile (do NOT use filefrag)"
    offset=$(btrfs inspect-internal map-swapfile -r "$SWAPFILE")
fi

if [[ -z "$offset" ]]; then
    echo "ERROR: could not determine resume_offset"
    exit 1
fi

echo "==> resume_offset=$offset"
echo "==> resume device: $LUKS_DEV"

if [[ -f "$CMDLINE_FILE" ]]; then
    if grep -q 'resume_offset=' "$CMDLINE_FILE"; then
        sed -i "s/resume_offset=[0-9]*/resume_offset=$offset/" "$CMDLINE_FILE"
    else
        sed -i "s|$| resume_offset=$offset|" "$CMDLINE_FILE"
    fi
    echo "==> Updated $CMDLINE_FILE:"
    grep -oE 'resume[^ ]*' "$CMDLINE_FILE" || true
fi

echo "$offset" > /sys/power/resume_offset
echo "$LUKS_DEV" > /sys/power/resume 2>/dev/null || true

echo ""
echo "Next:"
echo "  sudo mkinitcpio -p linux-surface"
echo "  sudo reboot"
echo "  systemctl hibernate"