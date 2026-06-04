#!/usr/bin/sh
# Surface Pro - touchscreen/stylus fix on sleep/resume
# Unloads THC/QuickSPI/SAM modules before sleep to avoid intel_quickspi
# quick_suspend returning -110, reloads and restarts iptsd on resume.

case $1 in
  pre)
    iptsd-systemd -- stop

    # Unload in reverse dependency order:
    #   surface_serial_hub → intel_quickspi → intel_thc
    modprobe -r surface_serial_hub
    modprobe -r intel_quickspi
    modprobe -r intel_thc
    ;;

  post)
    # Load in dependency order: intel_thc first (intel_quickspi depends on it)
    modprobe intel_thc
    modprobe intel_quickspi
    modprobe surface_serial_hub

    # Force udev to recognize the newly loaded modules/devices immediately.
    # This ensures 'udevadm settle' actually waits for these specific devices.
    udevadm trigger

    # Wait for udev to finish processing device events before starting iptsd.
    # Without this, iptsd races the device initialization and fails on first
    # try, causing systemd to retry with a delay.
    # NOTE: 26/05/30 Changed timeout to 10 because sometimes touchscreen didn't work after wake-up
    udevadm settle --timeout=10

    iptsd-systemd -- start
    ;;
esac
