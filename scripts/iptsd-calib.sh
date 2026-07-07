#!/usr/bin/env bash
# Select the active iptsd touch-contact calibration for the Surface digitizer.
# The repo ships three iptsd-calibrate outputs at different "slack" levels; the
# active one (installed to /etc/iptsd.d/91-calibration-045E-0C7F.conf) sets the
# Contacts SizeMin/SizeMax/AspectMin/AspectMax, i.e. which blobs count as a real
# touch. Looser slack (bigger number) accepts smaller/lighter contacts -> more
# sensitive / fewer missed touches, at the cost of more ghost/palm risk.
#
#   0mm   strict   (SizeMin 0.686) — most rejection
#   2mm   medium   (SizeMin 0.500)
#   10mm  loose    (SizeMin 0.100) — most sensitive
#
# Requires root (writes /etc/iptsd.d and restarts iptsd).
# Usage: sudo iptsd-calib.sh {0mm|2mm|10mm|show}
set -u

DROPIN=/etc/iptsd.d/91-calibration-045E-0C7F.conf
# repo dir = parent of this script's dir
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ACTION="${1:-show}"

if [ "$ACTION" = "show" ]; then
    echo "  Active calibration ($DROPIN):"
    grep -E 'Size|Aspect' "$DROPIN" 2>/dev/null | sed 's/^/    /' || echo "    (none installed)"
    exit 0
fi

case "$ACTION" in 0mm|2mm|10mm) ;; *) echo "Usage: $0 {0mm|2mm|10mm|show}"; exit 1 ;; esac

SRC=$(ls "$REPO"/iptsd_calib_045E_0C7F_*_"$ACTION".conf 2>/dev/null | head -1)
[ -f "$SRC" ] || { echo "calib source for '$ACTION' not found in $REPO"; exit 1; }

if [ "$(id -u)" != "0" ]; then echo "run as root (sudo)"; exit 1; fi

mkdir -p /etc/iptsd.d
install -m 644 "$SRC" "$DROPIN"
echo "  Installed $ACTION calibration -> $DROPIN"
grep -E 'Size|Aspect' "$DROPIN" | sed 's/^/    /'

# Restart iptsd so the new calibration takes effect.
if command -v iptsd-systemd >/dev/null 2>&1; then
    iptsd-systemd -- restart 2>/dev/null && echo "  iptsd restarted." || echo "  (iptsd restart failed — restart manually)"
else
    systemctl restart 'iptsd@*' 2>/dev/null || echo "  (restart iptsd manually)"
fi
