#!/usr/bin/env bash
# KDE Suspend - Common utilities

# --- Configuration (override via environment or systemd Environment=) ---
GRACE_PERIOD="${KDE_SUSPEND_GRACE:-3}"
POLL_INTERVAL="${KDE_SUSPEND_POLL:-2}"
SCAN_INTERVAL="${KDE_SUSPEND_SCAN:-30}"

# --- Paths ---
STATE_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/kde-suspend"
LID_STATE_FILE="$STATE_DIR/lid-stopped-pids"
FOCUS_STATE_FILE="$STATE_DIR/focus-stopped-pids"
WIFI_STATE_FILE="$STATE_DIR/wifi-state"
BT_STATE_FILE="$STATE_DIR/bt-state"

mkdir -p "$STATE_DIR"

# --- Exclude patterns (never suspend these) ---
EXCLUDE_PATTERNS=(
    # KDE / Plasma core
    plasmashell kwin_wayland kwin_x11 kwin_wayland_wrapper
    kded5 kded6 kglobalaccel kactivitymanagerd
    polkit-kde-auth xdg-desktop-portal xdg-desktop-portal-kde xdg-desktop-portal-gtk
    baloo_file baloo_file_ext kwalletd ksmserver krunner
    kscreen_backend discover_notifier
    startplasma plasma-browser-int
    # Session / system
    systemd dbus-daemon dbus-broker
    pipewire pipewire-pulse wireplumber pulseaudio
    at-spi-bus-laun at-spi2-registr
    ibus-daemon fcitx5 fcitx
    ssh-agent gpg-agent
    # Terminal emulators — pty 상태가 SIGSTOP/CONT 후 깨짐
    ghostty alacritty kitty wezterm foot xterm rxvt urxvt
    konsole yakuake xfce4-terminal tilix terminator
    # Terminal multiplexers
    tmux screen zellij
    # Shells (fallback /proc 스캔 시 안전망)
    bash zsh fish sh dash
    # Our own daemons
    lid-suspend focus-suspend
)

# --- Logging ---
log() {
    logger -t "kde-suspend" "$1" 2>/dev/null || true
    echo "[$(date '+%H:%M:%S')] $1"
}

# --- Process helpers ---

is_excluded() {
    local pid=$1
    local comm
    comm=$(cat "/proc/$pid/comm" 2>/dev/null) || return 0
    for pat in "${EXCLUDE_PATTERNS[@]}"; do
        [[ "$comm" == "$pat"* ]] && return 0
    done
    return 1
}

get_process_tree() {
    local pid=$1
    echo "$pid"
    for child in $(pgrep -P "$pid" 2>/dev/null); do
        get_process_tree "$child"
    done
}

# Returns PIDs currently outputting audio
# PipeWire: "Corked: no" / PulseAudio: "State: RUNNING"
get_audio_pids() {
    pactl list sink-inputs 2>/dev/null | awk '
        /Sink Input #/             { state = ""; corked = "" }
        /State:/                   { state = $2 }
        /Corked:/                  { corked = $2 }
        /application\.process\.id/ {
            gsub(/"/, "", $NF)
            if (state == "RUNNING" || corked == "no") print $NF
        }
    '
}

# Returns binary basenames of processes currently outputting audio
get_audio_binaries() {
    pactl list sink-inputs 2>/dev/null | awk '
        /Sink Input #/                  { state = ""; corked = ""; bin = "" }
        /State:/                        { state = $2 }
        /Corked:/                       { corked = $2 }
        /application\.process\.binary/ {
            gsub(/"/, "", $NF)
            n = split($NF, a, "/"); bin = a[n]
            if (state == "RUNNING" || corked == "no") print bin
        }
    '
}

is_playing_media() {
    local pid=$1
    local audio_pids="${2:-$(get_audio_pids)}"
    [[ -z "$audio_pids" ]] && return 1

    # 1. PID 트리 직접 매칭
    for p in $(get_process_tree "$pid"); do
        echo "$audio_pids" | grep -qx "$p" && return 0
    done

    # 2. 프로세스 바이너리 이름으로 매칭 (Firefox 등 멀티프로세스 앱 대응)
    local comm
    comm=$(cat "/proc/$pid/comm" 2>/dev/null) || return 1
    get_audio_binaries | grep -qix "^${comm}$" && return 0

    return 1
}

# --- Window helpers (kdotool → xdotool → wmctrl) ---

get_active_window_pid() {
    if command -v kdotool &>/dev/null; then
        kdotool getactivewindow getwindowpid 2>/dev/null
    elif command -v xdotool &>/dev/null; then
        xdotool getactivewindow getwindowpid 2>/dev/null
    else
        return 1
    fi
}

get_window_pids() {
    if command -v kdotool &>/dev/null; then
        for wid in $(kdotool search "" 2>/dev/null); do
            kdotool getwindowpid "$wid" 2>/dev/null
        done | sort -un
    elif command -v xdotool &>/dev/null; then
        for wid in $(xdotool search --name "" 2>/dev/null); do
            xdotool getwindowpid "$wid" 2>/dev/null
        done | sort -un
    elif command -v wmctrl &>/dev/null; then
        wmctrl -l -p 2>/dev/null | awk '$3 != 0 {print $3}' | sort -un
    else
        # Fallback: user processes with WAYLAND_DISPLAY or DISPLAY
        local uid
        uid=$(id -u)
        for pid in $(pgrep -u "$uid"); do
            grep -qzE '^(DISPLAY|WAYLAND_DISPLAY)=' "/proc/$pid/environ" 2>/dev/null && echo "$pid"
        done | sort -un
    fi
}

# 외장 모니터 연결 여부 (DRM connector 수로 판단)
has_external_display() {
    local count=0
    for f in /sys/class/drm/card*/card*-*/status; do
        [[ "$(cat "$f" 2>/dev/null)" == "connected" ]] && ((count++))
    done
    (( count > 1 ))
}

# 해당 PID의 창이 화면에 보이는지 (최소화 안 됨)
# kdotool 우선 (KDE Wayland 네이티브), xdotool은 X11 전용
has_visible_window() {
    local pid=$1
    if command -v kdotool &>/dev/null; then
        local found=0 cur_desktop wid
        cur_desktop=$(kdotool get_desktop 2>/dev/null)
        # kdotool search --pid 는 PID 필터가 동작하지 않으므로
        # 전체 창을 순회하며 getwindowpid 로 직접 필터링
        while IFS= read -r wid; do
            [[ "$(kdotool getwindowpid "$wid" 2>/dev/null)" == "$pid" ]] || continue
            found=1
            if command -v qdbus &>/dev/null; then
                local info
                info=$(qdbus org.kde.KWin /KWin getWindowInfo "$wid" 2>/dev/null)
                grep -q "^minimized: true$" <<< "$info" && continue
            fi
            if [[ -n "$cur_desktop" ]]; then
                local win_desktop
                win_desktop=$(kdotool get_desktop_for_window "$wid" 2>/dev/null)
                [[ "$win_desktop" == "null" || "$win_desktop" == "$cur_desktop" ]] && return 0
                continue
            else
                return 0
            fi
        done < <(kdotool search "" 2>/dev/null)
        (( found )) && return 1
        return 0
    elif command -v xdotool &>/dev/null; then
        [[ -n "${WAYLAND_DISPLAY:-}" ]] && return 0
        [[ -n "$(xdotool search --pid "$pid" --onlyvisible 2>/dev/null)" ]]
    else
        return 0
    fi
}

# --- Suspend / Resume ---

suspend_pid() {
    local pid=$1 state_file=$2
    grep -qx "$pid" "$state_file" 2>/dev/null && return 0
    [[ -d "/proc/$pid" ]] || return 1
    # Skip if already stopped (T state)
    local st
    st=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null) || return 1
    [[ "$st" == "T" ]] && return 0
    kill -STOP "$pid" 2>/dev/null && echo "$pid" >> "$state_file"
}

resume_pid() {
    local pid=$1 state_file=$2
    grep -qx "$pid" "$state_file" 2>/dev/null || return 0
    kill -CONT "$pid" 2>/dev/null || true
    sed -i "/^${pid}$/d" "$state_file" 2>/dev/null || true
}

suspend_tree() {
    local pid=$1 state_file=$2
    local name count=0
    name=$(cat "/proc/$pid/comm" 2>/dev/null || echo "?")
    for p in $(get_process_tree "$pid"); do
        suspend_pid "$p" "$state_file" && ((count++)) || true
    done
    ((count > 0)) && log "STOP  $name (PID $pid, ${count}p)"
}

resume_tree() {
    local pid=$1 state_file=$2
    local name count=0
    name=$(cat "/proc/$pid/comm" 2>/dev/null || echo "?")
    for p in $(get_process_tree "$pid"); do
        if grep -qx "$p" "$state_file" 2>/dev/null; then
            resume_pid "$p" "$state_file"
            ((count++)) || true
        fi
    done
    ((count > 0)) && log "CONT  $name (PID $pid, ${count}p)"
}

resume_all() {
    local state_file=$1
    [[ -f "$state_file" ]] || return 0
    local count=0
    while read -r pid; do
        [[ -n "$pid" ]] && kill -CONT "$pid" 2>/dev/null && ((count++)) || true
    done < "$state_file"
    : > "$state_file"
    ((count > 0)) && log "CONT  all ($count processes from $state_file)"
}

# --- WiFi helpers ---

get_wifi_state() {
    if command -v nmcli &>/dev/null; then
        nmcli radio wifi 2>/dev/null
    elif command -v rfkill &>/dev/null; then
        rfkill list wifi 2>/dev/null | grep -q "Soft blocked: no" && echo "enabled" || echo "disabled"
    fi
}

set_wifi() {
    local state=$1   # "on" or "off"
    if command -v nmcli &>/dev/null; then
        nmcli radio wifi "$state" 2>/dev/null
    elif command -v rfkill &>/dev/null; then
        [[ "$state" == "off" ]] && rfkill block wifi || rfkill unblock wifi
    fi
}

# --- Bluetooth helpers ---

get_bt_state() {
    if command -v bluetoothctl &>/dev/null; then
        bluetoothctl show 2>/dev/null | awk '/Powered:/ {print $2; exit}'
    elif command -v rfkill &>/dev/null; then
        rfkill list bluetooth 2>/dev/null | grep -q "Soft blocked: no" && echo "yes" || echo "no"
    fi
}

set_bt() {
    local state=$1   # "on" or "off"
    if command -v bluetoothctl &>/dev/null; then
        bluetoothctl power "$state" 2>/dev/null
    elif command -v rfkill &>/dev/null; then
        [[ "$state" == "off" ]] && rfkill block bluetooth || rfkill unblock bluetooth
    fi
}
