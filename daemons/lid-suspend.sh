#!/usr/bin/env bash
# KDE Suspend - LID close + screen-off (power key / DPMS) daemon
#   - LID close → pause high-CPU processes (GUI + background builds like cargo, node, etc.)
#   - Power key or idle screen off (DPMS) → same
# Works on both AC and battery.
# Resume on LID open or screen on.
# Uses SIGSTOP on process trees. Excludes core system/terminals/media.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

# Separate state for explicit screen-off pauses (power key / DPMS)
SCREEN_STATE_FILE="$STATE_DIR/screen-stopped-pids"

cleanup() {
    log "lid-daemon exiting, resuming all..."
    resume_all "$LID_STATE_FILE"
    resume_all "$SCREEN_STATE_FILE"
    kill "$SCREEN_POLLER_PID" 2>/dev/null || true
    exit 0
}
trap cleanup SIGTERM SIGINT

handle_lid_close() {
    if has_external_display; then
        log "LID closed — external display active, skipping suspend"
        return
    fi
    log "LID closed — suspending processes (GUI + high-CPU background)"
    local audio_pids
    audio_pids=$(get_audio_pids)

    for pid in $(get_window_pids); do
        is_excluded "$pid" && continue
        is_playing_media "$pid" "$audio_pids" && {
            log "SKIP  $(cat /proc/$pid/comm 2>/dev/null) (audio)"
            continue
        }
        suspend_tree "$pid" "$LID_STATE_FILE"
    done

    # Also catch pure CLI / background high-CPU work (cargo build, node, make, etc.)
    # even if they have no window (launched from terminal/tmux).
    suspend_all_user_processes "$LID_STATE_FILE" "$audio_pids"
}

handle_lid_open() {
    log "LID opened — resuming lid-paused"
    resume_all "$LID_STATE_FILE"
}

handle_screen_off() {
    log "Screen off (power key / DPMS) — suspending processes (GUI + high-CPU background)"
    local audio_pids
    audio_pids=$(get_audio_pids)

    for pid in $(get_window_pids); do
        is_excluded "$pid" && continue
        is_playing_media "$pid" "$audio_pids" && {
            log "SKIP  $(cat /proc/$pid/comm 2>/dev/null) (audio)"
            continue
        }
        suspend_tree "$pid" "$SCREEN_STATE_FILE"
    done

    # Catch background CLI CPU hogs too
    suspend_all_user_processes "$SCREEN_STATE_FILE" "$audio_pids"
}

handle_screen_on() {
    log "Screen on — resuming screen-paused processes"
    resume_all "$SCREEN_STATE_FILE"
}

# Poll DPMS state (in background) to catch power-key screen off (and idle blank).
# Works on AC and battery. Polling is simple and matches style of other watchers; fires only on transitions.
start_screen_poller() {
    (
        prev_off=false
        while true; do
            sleep "${POLL_INTERVAL:-2}"
            cur_off=false
            is_dpms_off && cur_off=true

            if [[ "$cur_off" == true && "$prev_off" == false ]]; then
                handle_screen_off
            elif [[ "$cur_off" == false && "$prev_off" == true ]]; then
                handle_screen_on
            fi
            prev_off=$cur_off
        done
    ) &
    SCREEN_POLLER_PID=$!
}

# --- Startup ---
# Resume any leftover from a previous crash
resume_all "$LID_STATE_FILE"
resume_all "$SCREEN_STATE_FILE"

log "lid-daemon started (monitoring logind LidClosed + DPMS screen state)"

start_screen_poller

# --- Main: watch logind property changes ---
gdbus monitor --system \
    --dest org.freedesktop.login1 \
    --object-path /org/freedesktop/login1 2>/dev/null |
while read -r line; do
    if [[ "$line" == *"LidClosed"*"<true>"* ]]; then
        handle_lid_close
    elif [[ "$line" == *"LidClosed"*"<false>"* ]]; then
        handle_lid_open
    fi
done

log "lid-daemon: gdbus monitor exited unexpectedly"
exit 1
