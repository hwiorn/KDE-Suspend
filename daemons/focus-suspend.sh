#!/usr/bin/env bash
# KDE Suspend - Focus-based suspend daemon
# Suspends processes whose windows lost focus (after grace period).
# Resumes them immediately when focused again.
# Skips media-playing processes.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

declare -A UNFOCUS_TIME   # PID → epoch when it lost focus
CURRENT_PID=""

cleanup() {
    log "focus-daemon exiting, resuming all..."
    resume_all "$FOCUS_STATE_FILE"
    exit 0
}
trap cleanup SIGTERM SIGINT

# Register all existing non-active windows on startup
init_tracking() {
    resume_all "$FOCUS_STATE_FILE"   # clean up previous crash

    local active
    active=$(get_active_window_pid) || return
    CURRENT_PID="$active"

    local now
    now=$(date +%s)
    for pid in $(get_window_pids); do
        [[ "$pid" == "$active" ]] && continue
        is_excluded "$pid" && continue
        UNFOCUS_TIME[$pid]=$now
    done
    log "focus-daemon started (poll=${POLL_INTERVAL}s, grace=${GRACE_PERIOD}s, tracking ${#UNFOCUS_TIME[@]} windows)"
}

# --- Main loop ---
init_tracking

last_scan=$(date +%s)

while true; do
    now=$(date +%s)

    # 1. Detect focus change
    new_pid=$(get_active_window_pid 2>/dev/null) || { sleep "$POLL_INTERVAL"; continue; }

    if [[ -n "$new_pid" && "$new_pid" != "$CURRENT_PID" ]]; then
        # Resume newly focused window (if we suspended it)
        resume_tree "$new_pid" "$FOCUS_STATE_FILE"
        unset "UNFOCUS_TIME[$new_pid]" 2>/dev/null || true

        # Start grace timer for previously focused window
        if [[ -n "$CURRENT_PID" && "$CURRENT_PID" != "0" ]]; then
            UNFOCUS_TIME[$CURRENT_PID]=$now
        fi

        CURRENT_PID="$new_pid"
    fi

    # 2. Suspend windows past grace period
    audio_pids=$(get_audio_pids)
    for pid in "${!UNFOCUS_TIME[@]}"; do
        elapsed=$(( now - ${UNFOCUS_TIME[$pid]} ))
        (( elapsed < GRACE_PERIOD )) && continue

        if is_excluded "$pid"; then
            unset "UNFOCUS_TIME[$pid]"
        elif is_playing_media "$pid" "$audio_pids"; then
            # 미디어 재생 중 → 추적 중단 (재생 끝나면 포커스 변경 시 재추적)
            unset "UNFOCUS_TIME[$pid]"
        elif has_visible_window "$pid"; then
            # 보이는 창 → 타이머 리셋, 나중에 최소화되면 그때 suspend
            UNFOCUS_TIME[$pid]=$now
        else
            # 최소화/숨김 상태 → suspend
            suspend_tree "$pid" "$FOCUS_STATE_FILE"
            unset "UNFOCUS_TIME[$pid]"
        fi
    done

    # 3. Periodic scan for new windows we haven't seen
    if (( now - last_scan >= SCAN_INTERVAL )); then
        for pid in $(get_window_pids); do
            [[ "$pid" == "$CURRENT_PID" ]] && continue
            is_excluded "$pid" && continue
            # Add only if not already tracked or suspended
            if [[ -z "${UNFOCUS_TIME[$pid]:-}" ]] && \
               ! grep -qx "$pid" "$FOCUS_STATE_FILE" 2>/dev/null; then
                UNFOCUS_TIME[$pid]=$now
            fi
        done
        last_scan=$now
    fi

    sleep "$POLL_INTERVAL"
done
