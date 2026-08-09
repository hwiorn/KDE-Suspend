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
    # Wallet / secret service — freezing it breaks secret retrieval on resume:
    # kwalletd times out, kwalletmanager crashes, and Wi-Fi can't get its
    # password (NetworkManager stays at need-auth). ksecretd was NOT covered
    # by the kwalletd prefix and got frozen.
    ksecretd kwalletmanager kwalletmanager5 kwallet_pam org_kde_kwalletd
    # Screen locker greeter — MUST stay responsive on resume to accept the
    # password; freezing it leaves the lock screen unable to take input.
    kscreenlocker kscreenlocker_greet kscreenlocker_g kscreenlocker_greet_wrapper
    # PowerDevil — owns brightness/DPMS/battery; must keep running while screen off
    org_kde_powerde org_kde_powerdevil powerdevil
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
    # Daemon helper children — NEVER freeze. These are spawned by our own
    # daemons (gdbus = logind D-Bus monitor, sleep = poll/grace timers). They
    # are never CPU hogs, and freezing one deadlocks the daemon that waits on
    # it: on 2026-06-27 the screen-off sweep STOPped power-suspend's grace
    # `sleep` child and the lid `gdbus` monitors, hanging every daemon so the
    # machine never suspended/hibernated for ~21h. (cgroup check below is the
    # primary guard; this is defense-in-depth.)
    gdbus sleep
    # Our own daemons
    lid-suspend focus-suspend power-suspend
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
    # Never freeze KDE/Plasma processes. The SIGSTOP sweep targets non-KDE
    # CPU-heavy apps only; freezing KDE services (ksecretd, kwalletd, kded,
    # kglobalaccel, the greeter, powerdevil, …) breaks secrets/wallet/Wi-Fi-
    # password/lock-screen on resume. This namespace rule covers all current
    # and future KDE binaries so they need not be enumerated one by one.
    case "$comm" in
        k[a-z]*|plasma*|plasma-*|org_kde*|org.kde*|kf[0-9]*) return 0 ;;
    esac
    return 1
}

# True if PID belongs to one of the kde-suspend daemon services (the daemon
# itself or ANY descendant). Helper children run as comm=bash/gdbus/sleep/...,
# so a comm check misses them — and freezing a daemon's `sleep` or `gdbus`
# child deadlocks the daemon (it blocks forever on the stopped child), which is
# exactly what stranded the machine awake for ~21h on 2026-06-27. Matching by
# systemd cgroup protects the entire service subtree regardless of comm.
is_own_daemon() {
    local pid=$1 cg
    cg=$(cat "/proc/$pid/cgroup" 2>/dev/null) || return 1
    case "$cg" in
        *kde-lid-suspend.service*|*kde-focus-suspend.service*|*kde-power-suspend.service*)
            return 0 ;;
    esac
    return 1
}

# True if PID is in the foreground process group of its controlling terminal.
# Stopping such a process (a raw-mode TUI like claude/vim/less) corrupts the
# pty termios and breaks keyboard input after resume, so we never pause it.
# Background terminal jobs (e.g. `cargo build &`) have pgrp != tpgid and are
# still eligible for pausing.
is_terminal_foreground() {
    local pid=$1
    local stat rest
    stat=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
    # Drop "pid (comm) " prefix; comm may contain spaces/parens, so split on
    # the last ") ". Remaining fields start at state(3): pgrp is index 2,
    # tty_nr index 4, tpgid index 5 (0-based into the rest array).
    rest="${stat##*) }"
    local arr
    read -ra arr <<< "$rest"
    local pgrp="${arr[2]}" tty_nr="${arr[4]}" tpgid="${arr[5]}"
    [[ "$tty_nr" == "0" || -z "$tpgid" ]] && return 1   # no controlling tty
    [[ "$pgrp" == "$tpgid" ]]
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

# --- Battery / power source detection (shared) ---
find_ac_online_file() {
    for ps in /sys/class/power_supply/*/; do
        [[ "$(cat "${ps}type" 2>/dev/null)" == "Mains" ]] && echo "${ps}online" && return
    done
}

is_on_battery() {
    local f
    f=$(find_ac_online_file)
    [[ -n "$f" && "$(cat "$f" 2>/dev/null)" != "1" ]]
}

# Current battery charge as an integer percent (0-100), echoed to stdout.
# Returns non-zero (and echoes nothing) if no battery capacity is readable.
battery_capacity() {
    local ps cap
    for ps in /sys/class/power_supply/*/; do
        [[ "$(cat "${ps}type" 2>/dev/null)" == "Battery" ]] || continue
        cap=$(cat "${ps}capacity" 2>/dev/null) || continue
        [[ "$cap" =~ ^[0-9]+$ ]] || continue
        echo "$cap"
        return 0
    done
    return 1
}

# DPMS screen state: true if the main built-in panel (eDP/LVDS/DSI) is Off.
# Covers both common sysfs layouts:
#   /sys/class/drm/card1-eDP-1/dpms   (flattened, this system)
#   /sys/class/drm/card0/card0-eDP-1/dpms
# Only the internal laptop panel matters for "screen off" intent.
is_dpms_off() {
    local f state
    # Direct under /sys/class/drm (common on some laptops incl. this Surface)
    for f in /sys/class/drm/card*-eDP-*/dpms \
             /sys/class/drm/card*-LVDS-*/dpms \
             /sys/class/drm/card*-DSI-*/dpms; do
        [[ -f "$f" ]] || continue
        state=$(cat "$f" 2>/dev/null | tr '[:upper:]' '[:lower:]')
        [[ "$state" == "off" ]] && return 0
    done
    # Under per-card subdir
    for f in /sys/class/drm/card*/card*-eDP-*/dpms \
             /sys/class/drm/card*/card*-LVDS-*/dpms \
             /sys/class/drm/card*/card*-DSI-*/dpms; do
        [[ -f "$f" ]] || continue
        state=$(cat "$f" 2>/dev/null | tr '[:upper:]' '[:lower:]')
        [[ "$state" == "off" ]] && return 0
    done
    return 1
}

# 해당 PID의 창이 화면에 보이는지 (최소화/다른 데스크탑/가려짐 판별)
# 판별 순서: minimized → 다른 가상 데스크탑 → active 창에 완전히 가려짐 → 보임
has_visible_window() {
    local pid=$1
    if command -v kdotool &>/dev/null; then
        local found=0 cur_desktop ax="" ay="" aw="" ah=""
        cur_desktop=$(kdotool get_desktop 2>/dev/null)

        # 포커스된 창의 geometry를 한 번만 가져와 occlusion 판별에 재사용
        if command -v qdbus &>/dev/null; then
            local active_wid ainfo
            active_wid=$(kdotool getactivewindow 2>/dev/null)
            if [[ -n "$active_wid" ]]; then
                ainfo=$(qdbus org.kde.KWin /KWin getWindowInfo "$active_wid" 2>/dev/null)
                ax=$(awk '/^x:/{print $2}' <<< "$ainfo")
                ay=$(awk '/^y:/{print $2}' <<< "$ainfo")
                aw=$(awk '/^width:/{print $2}' <<< "$ainfo")
                ah=$(awk '/^height:/{print $2}' <<< "$ainfo")
            fi
        fi

        while IFS= read -r wid; do
            [[ "$(kdotool getwindowpid "$wid" 2>/dev/null)" == "$pid" ]] || continue
            found=1
            local info="" x="" y="" w="" h=""
            if command -v qdbus &>/dev/null; then
                info=$(qdbus org.kde.KWin /KWin getWindowInfo "$wid" 2>/dev/null)
                grep -q "^minimized: true$" <<< "$info" && continue
                x=$(awk '/^x:/{print $2}' <<< "$info")
                y=$(awk '/^y:/{print $2}' <<< "$info")
                w=$(awk '/^width:/{print $2}' <<< "$info")
                h=$(awk '/^height:/{print $2}' <<< "$info")
            fi
            # 다른 가상 데스크탑 체크
            if [[ -n "$cur_desktop" ]]; then
                local win_desktop
                win_desktop=$(kdotool get_desktop_for_window "$wid" 2>/dev/null)
                [[ "$win_desktop" != "null" && "$win_desktop" != "$cur_desktop" ]] && continue
            fi
            # Occlusion: active 창의 bbox가 이 창을 완전히 포함하면 가려진 것
            # geometry 값이 소수점일 수 있으므로 정수 변환 후 비교
            if [[ -n "$ax" && -n "$x" && -n "$w" ]]; then
                local ix iy iw ih iax iay iaw iah
                ix=${x%.*}; iy=${y%.*}; iw=${w%.*}; ih=${h%.*}
                iax=${ax%.*}; iay=${ay%.*}; iaw=${aw%.*}; iah=${ah%.*}
                (( iax <= ix && iay <= iy && iax + iaw >= ix + iw && iay + iah >= iy + ih )) && continue
            fi
            return 0  # 보임: 최소화 아님 + 현재 데스크탑 + 가려지지 않음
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

# --- Broad user process pause (for high-CPU background work: cargo, node, make, python, etc.) ---
# Scans all processes of the current user. This catches CLI/background jobs that have no window.
# Skips excluded patterns (terminals, shells, core daemons, media).
# Call this in addition to the window-based logic for complete coverage.
suspend_all_user_processes() {
    local state_file=$1
    local audio_pids="${2:-$(get_audio_pids)}"
    local uid
    uid=$(id -u)

    local stopped=0
    for pid in $(pgrep -u "$uid" 2>/dev/null); do
        is_excluded "$pid" && continue

        # Never pause our own daemons or any of their helper children (gdbus
        # monitors, sleep/grace timers). comm of the daemons is "bash" and the
        # children are "gdbus"/"sleep", so a comm check is unreliable — match by
        # the systemd service cgroup instead (covers the whole subtree).
        is_own_daemon "$pid" && continue

        if is_playing_media "$pid" "$audio_pids"; then
            continue
        fi

        # Never pause a terminal's foreground process group (interactive TUIs);
        # stopping them corrupts the pty and breaks key input on resume.
        is_terminal_foreground "$pid" && continue

        # Only pause if not already stopped
        local st
        st=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null || echo "")
        [[ "$st" == "T" ]] && continue

        suspend_tree "$pid" "$state_file" 2>/dev/null || true
    done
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
