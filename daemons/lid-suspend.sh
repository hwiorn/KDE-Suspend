#!/usr/bin/env bash
# KDE Suspend - LID close/open daemon
# Suspends all non-KDE GUI processes on LID close, resumes on open.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

cleanup() {
    log "lid-daemon exiting, resuming all..."
    resume_all "$LID_STATE_FILE"
    exit 0
}
trap cleanup SIGTERM SIGINT

handle_lid_close() {
    if has_external_display; then
        log "LID closed — external display active, skipping suspend"
        return
    fi
    log "LID closed — suspending GUI processes"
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
}

handle_lid_open() {
    log "LID opened — resuming all"
    resume_all "$LID_STATE_FILE"
}

# --- Startup ---
# Resume any leftover from a previous crash
resume_all "$LID_STATE_FILE"

log "lid-daemon started (monitoring logind LidClosed)"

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
