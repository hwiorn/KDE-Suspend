#!/usr/bin/sh
# KDE Suspend - WiFi/BT save & restore on sleep/resume
# Installed to /etc/systemd/system-sleep/ alongside suspend_and_hibernate_fix.sh
#
# pre:  saves WiFi + BT power state, then disables both
# post: restores WiFi + BT to their pre-sleep state

STATE_DIR="/run/kde-suspend"
WIFI_STATE="$STATE_DIR/wifi-state"
BT_STATE="$STATE_DIR/bt-state"

mkdir -p "$STATE_DIR"

case $1 in
  pre)
    # --- WiFi ---
    if command -v nmcli >/dev/null 2>&1; then
      nmcli radio wifi > "$WIFI_STATE" 2>/dev/null
      nmcli radio wifi off 2>/dev/null
    elif command -v rfkill >/dev/null 2>&1; then
      rfkill list wifi 2>/dev/null | grep -q "Soft blocked: no" \
        && echo "enabled" > "$WIFI_STATE" \
        || echo "disabled" > "$WIFI_STATE"
      rfkill block wifi 2>/dev/null
    fi

    # --- Bluetooth ---
    if command -v bluetoothctl >/dev/null 2>&1; then
      bluetoothctl show 2>/dev/null \
        | awk '/Powered:/ {print $2; exit}' > "$BT_STATE"
      bluetoothctl power off 2>/dev/null
    elif command -v rfkill >/dev/null 2>&1; then
      rfkill list bluetooth 2>/dev/null | grep -q "Soft blocked: no" \
        && echo "yes" > "$BT_STATE" \
        || echo "no"  > "$BT_STATE"
      rfkill block bluetooth 2>/dev/null
    fi
    ;;

  post)
    # --- WiFi ---
    if [ -f "$WIFI_STATE" ]; then
      wifi=$(cat "$WIFI_STATE")
      if [ "$wifi" = "enabled" ]; then
        if command -v nmcli >/dev/null 2>&1; then
          nmcli radio wifi on 2>/dev/null
        elif command -v rfkill >/dev/null 2>&1; then
          rfkill unblock wifi 2>/dev/null
        fi
      fi
      rm -f "$WIFI_STATE"
    fi

    # --- Bluetooth ---
    if [ -f "$BT_STATE" ]; then
      bt=$(cat "$BT_STATE")
      if [ "$bt" = "yes" ]; then
        if command -v bluetoothctl >/dev/null 2>&1; then
          bluetoothctl power on 2>/dev/null
        elif command -v rfkill >/dev/null 2>&1; then
          rfkill unblock bluetooth 2>/dev/null
        fi
      fi
      rm -f "$BT_STATE"
    fi
    ;;
esac
