#!/usr/bin/env bash
# Permanent iptsd touch-sensitivity override drop-in.
#
# Sets the [Contacts] detection floor so light/brief finger contacts register:
#   NeutralValue        heatmap noise floor
#   ActivationThreshold signal a pixel needs (above neutral) to START a contact
#   DeactivationThreshold  signal to GROW a contact (auto = activation - 2, to
#                          keep the original hysteresis gap and avoid inversion)
# LOWER = catches lighter/smaller touches (fewer missed) at the cost of more
# ghost-touch risk. Device default is Neutral=10/Activation=20; we ship 5/14
# (measured: 20/20 small-tap detection, 0 ghosts).
#
# Installed to /etc/iptsd.d/92-kde-suspend-touch.conf — loaded AFTER
# 91-calibration-*.conf, so it overrides the base /etc/iptsd.conf values.
# Requires root (writes /etc/iptsd.d and restarts iptsd).
#
# Usage: sudo iptsd-sensitivity.sh {<neutral> [activation] | off | show}
set -u
DROPIN=/etc/iptsd.d/92-kde-suspend-touch.conf
N="${1:-show}"
A="${2:-}"

restart(){
    if command -v iptsd-systemd >/dev/null 2>&1; then
        iptsd-systemd -- restart 2>/dev/null && echo "  iptsd restarted." || echo "  (restart iptsd manually)"
    fi
}

case "$N" in
    show)
        echo "  Effective touch thresholds (last-loaded wins):"
        grep -rE "NeutralValue|ActivationThreshold|DeactivationThreshold" /etc/iptsd.conf /etc/iptsd.d/ 2>/dev/null | grep -v ':[[:space:]]*#' | sed 's/^/    /'
        exit 0 ;;
    off)
        [ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
        rm -f "$DROPIN"; echo "  Removed $DROPIN (reverts to base thresholds)"; restart; exit 0 ;;
    *[!0-9]*)
        echo "Usage: $0 {<neutral> [activation] | off | show}"; exit 1 ;;
esac

[ "$(id -u)" = 0 ] || { echo "run as root (sudo)"; exit 1; }
mkdir -p /etc/iptsd.d
{
    echo '# kde-suspend touch sensitivity override (see scripts/iptsd-sensitivity.sh)'
    echo '[Contacts]'
    echo "NeutralValue = $N"
    if [ -n "$A" ]; then
        D=$(( A > 2 ? A - 2 : 0 ))
        echo "ActivationThreshold = $A"
        echo "DeactivationThreshold = $D"
    fi
} > "$DROPIN"
echo "  Wrote $DROPIN: NeutralValue=$N${A:+ ActivationThreshold=$A DeactivationThreshold=$(( A > 2 ? A - 2 : 0 ))}"
restart
