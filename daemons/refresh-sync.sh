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

# Is KWin alive and answering? During the suspend and resume windows (and while
# kwin_wayland_wrapper respawns a crashed KWin) it is not: kscreen-doctor's Qt
# then cannot open the Wayland display, falls back to the xcb plugin, fails
# there too and calls qFatal() — it aborts and dumps core. So don't call it at
# such a moment. RLIMIT_CORE cannot save us here: with core_pattern piped to
# systemd-coredump the kernel dumps regardless of the limit.
kwin_ready() {
    timeout 3 gdbus call --session -d org.kde.KWin -o / \
        -m org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1
}

# kscreen-doctor wrapper: skip entirely unless KWin answers, and cap the runtime
# so a wedged compositor cannot stall the daemon.
ks() {
    kwin_ready || return 1
    timeout 10 kscreen-doctor "$@" 2>/dev/null
}

is_ac_online() {
    local online
    online=$(grep -rl "^Mains$" /sys/class/power_supply/*/type 2>/dev/null \
        | sed 's|/type$|/online|' | xargs cat 2>/dev/null | head -1)
    [[ "${online:-1}" == "1" ]]
}

# Internal panel output name (eDP-*/LVDS-*, or KScreen type 7 = Panel).
detect_output() {
    [[ -n "${REFRESH_OUTPUT:-}" ]] && { echo "$REFRESH_OUTPUT"; return; }
    ks -j | jq -r '
        .outputs[] | select(.enabled)
        | select((.name|test("eDP|LVDS")) or .type==7)
        | .name' | head -1
}

# "WxH@rate" of the output's current mode (resolution we must preserve).
current_mode() {
    local out=$1
    ks -j | jq -r --arg o "$out" '
        .outputs[] | select(.name==$o) as $x
        | $x.modes[] | select(.id==$x.currentModeId)
        | "\(.size.width)x\(.size.height)@\(.refreshRate)"'
}

apply() {
    local out cur res cur_rate target
    local quiet="${1:-0}"               # 1 = a retry; don't re-log the same failure
    out=$(detect_output)
    if [[ -z "$out" ]]; then
        (( quiet )) || log "no internal panel output found, will retry"
        return 1
    fi
    cur=$(current_mode "$out")          # e.g. 2880x1920@60
    res="${cur%@*}"                     # 2880x1920
    cur_rate="${cur#*@}"                # 60
    [[ -z "$res" ]] && { (( quiet )) || log "could not read current mode for $out"; return 1; }

    if is_ac_online; then target="$REFRESH_AC"; else target="$REFRESH_BAT"; fi

    if [[ "$cur_rate" == "$target" ]]; then
        return 0   # already at the right rate; don't flicker the screen
    fi

    if ks "output.${out}.mode.${res}@${target}"; then
        log "${out} ${res}: ${cur_rate}Hz → ${target}Hz ($(is_ac_online && echo AC || echo battery))"
    else
        log "FAILED to set ${out} ${res}@${target}"
        return 1
    fi
}

# Wait for the Plasma/KScreen session to be reachable before first apply.
for _ in $(seq 1 30); do
    [[ -n "$(detect_output)" ]] && break
    sleep 2
done

log "refresh-sync started (AC=${REFRESH_AC}Hz, battery=${REFRESH_BAT}Hz, poll=${POLL}s)"
apply || pending=1
last_ac=$(is_ac_online && echo 1 || echo 0)

trap 'exit 0' SIGTERM SIGINT

# pending: an apply is owed but the compositor was not reachable — retry each
# poll until it answers. This is what carries the rate across suspend/resume:
# the AC state often flips while we are asleep (unplugged, or the charger keeps
# feeding while suspended), and the resume window is exactly when kscreen-doctor
# cannot reach KWin yet.
pending="${pending:-0}"

while true; do
    before=$(date +%s)
    sleep "$POLL"
    # A sleep that took far longer than it should have means the machine was
    # suspended. KWin restores its own output config on resume (and is restarted
    # outright if it crashed), so re-assert our rate regardless of AC state.
    (( $(date +%s) - before > POLL + 5 )) && pending=1

    cur_ac=$(is_ac_online && echo 1 || echo 0)
    if [[ "$cur_ac" != "$last_ac" ]]; then
        last_ac="$cur_ac"
        pending=1
    fi

    if (( pending )); then
        if apply "$(( pending > 1 ? 1 : 0 ))"; then
            pending=0
        else
            pending=$(( pending + 1 ))
        fi
    fi
done
