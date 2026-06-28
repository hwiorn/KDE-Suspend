#!/usr/bin/env bash
# KDE Suspend - Display refresh-rate switcher (AC vs battery)
# Runs as the user inside the Wayland/Plasma session (talks to KWin via the
# session bus through kscreen-doctor). On AC: high refresh; on battery: low
# refresh. Resolution and scale are preserved — only the refresh rate of the
# internal panel changes.
#
# Settings (override in /etc/kde-suspend.conf or ~/.config/kde-suspend.conf):
#   REFRESH_AC       refresh rate on AC          (default: 120)
#   REFRESH_BAT      refresh rate on battery     (default: 60)
#   REFRESH_OUTPUT   output name, e.g. eDP-1     (default: auto-detect)
#   REFRESH_POLL     AC poll interval seconds    (default: 5)

[[ -f /etc/kde-suspend.conf ]] && source /etc/kde-suspend.conf
[[ -f "$HOME/.config/kde-suspend.conf" ]] && source "$HOME/.config/kde-suspend.conf"

REFRESH_AC="${REFRESH_AC:-120}"
REFRESH_BAT="${REFRESH_BAT:-60}"
POLL="${REFRESH_POLL:-5}"

log() { logger -t "kde-suspend-refresh" "$1"; }

is_ac_online() {
    local online
    online=$(grep -rl "^Mains$" /sys/class/power_supply/*/type 2>/dev/null \
        | sed 's|/type$|/online|' | xargs cat 2>/dev/null | head -1)
    [[ "${online:-1}" == "1" ]]
}

# Internal panel output name (eDP-*/LVDS-*, or KScreen type 7 = Panel).
detect_output() {
    [[ -n "${REFRESH_OUTPUT:-}" ]] && { echo "$REFRESH_OUTPUT"; return; }
    kscreen-doctor -j 2>/dev/null | jq -r '
        .outputs[] | select(.enabled)
        | select((.name|test("eDP|LVDS")) or .type==7)
        | .name' | head -1
}

# "WxH@rate" of the output's current mode (resolution we must preserve).
current_mode() {
    local out=$1
    kscreen-doctor -j 2>/dev/null | jq -r --arg o "$out" '
        .outputs[] | select(.name==$o) as $x
        | $x.modes[] | select(.id==$x.currentModeId)
        | "\(.size.width)x\(.size.height)@\(.refreshRate)"'
}

apply() {
    local out cur res cur_rate target
    out=$(detect_output)
    if [[ -z "$out" ]]; then
        log "no internal panel output found, skipping"
        return 1
    fi
    cur=$(current_mode "$out")          # e.g. 2880x1920@60
    res="${cur%@*}"                     # 2880x1920
    cur_rate="${cur#*@}"                # 60
    [[ -z "$res" ]] && { log "could not read current mode for $out"; return 1; }

    if is_ac_online; then target="$REFRESH_AC"; else target="$REFRESH_BAT"; fi

    if [[ "$cur_rate" == "$target" ]]; then
        return 0   # already at the right rate; don't flicker the screen
    fi

    if kscreen-doctor "output.${out}.mode.${res}@${target}" 2>/dev/null; then
        log "${out} ${res}: ${cur_rate}Hz → ${target}Hz ($(is_ac_online && echo AC || echo battery))"
    else
        log "FAILED to set ${out} ${res}@${target}"
    fi
}

# Wait for the Plasma/KScreen session to be reachable before first apply.
for _ in $(seq 1 30); do
    [[ -n "$(detect_output)" ]] && break
    sleep 2
done

log "refresh-sync started (AC=${REFRESH_AC}Hz, battery=${REFRESH_BAT}Hz, poll=${POLL}s)"
apply
last_ac=$(is_ac_online && echo 1 || echo 0)

trap 'exit 0' SIGTERM SIGINT

while true; do
    sleep "$POLL"
    cur_ac=$(is_ac_online && echo 1 || echo 0)
    if [[ "$cur_ac" != "$last_ac" ]]; then
        last_ac="$cur_ac"
        apply
    fi
done
