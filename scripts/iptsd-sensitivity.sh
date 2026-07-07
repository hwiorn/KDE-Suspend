#!/usr/bin/env bash
# Permanent iptsd touch-sensitivity override drop-in.
#
# Sets [Contacts] NeutralValue (the heatmap noise floor). LOWER = lighter/briefer
# contacts are detected (fewer missed quick "flick" taps), at the cost of more
# ghost-touch risk. iptsd default is 10 for this device; we ship 6.
#
# Installed to /etc/iptsd.d/92-kde-suspend-touch.conf — loaded AFTER
# 91-calibration-*.conf, so it overrides the base /etc/iptsd.conf value.
# Requires root (writes /etc/iptsd.d and restarts iptsd).
#
# Usage: sudo iptsd-sensitivity.sh {<int>|off|show}
set -u
DROPIN=/etc/iptsd.d/92-kde-suspend-touch.conf
V="${1:-show}"

restart(){
    if command -v iptsd-systemd >/dev/null 2>&1; then
        iptsd-systemd -- restart 2>/dev/null && echo "  iptsd restarted." || echo "  (restart iptsd manually)"
    fi
}

case "$V" in
    show)
        echo "  Effective NeutralValue:"
        grep -rE "NeutralValue" /etc/iptsd.conf /etc/iptsd.d/ 2>/dev/null | grep -v '^\s*[^:]*:\s*#' | sed 's/^/    /'
        exit 0 ;;
    off)
        [ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
        rm -f "$DROPIN"; echo "  Removed $DROPIN (reverts to base NeutralValue)"; restart; exit 0 ;;
    *[!0-9]*)
        echo "Usage: $0 {<int>|off|show}"; exit 1 ;;
esac

[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
mkdir -p /etc/iptsd.d
printf '# kde-suspend touch sensitivity override (see scripts/iptsd-sensitivity.sh)\n[Contacts]\nNeutralValue = %s\n' "$V" > "$DROPIN"
echo "  NeutralValue = $V -> $DROPIN"
restart
