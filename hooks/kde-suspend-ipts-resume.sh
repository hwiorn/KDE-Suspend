#!/bin/sh
# KDE Suspend - trigger Surface touchscreen recovery the instant we resume.
#
# Runs as a system-sleep 'post' hook (guaranteed to fire right after resume,
# unlike a WantedBy=sleep.target service which starts at sleep-ENTRY and gets
# frozen across hibernate). Launches the recovery as a transient unit with
# --no-block so it starts immediately without delaying resume completion.
case "$1" in
    post)
        systemd-run --no-block --collect \
            --unit=kde-suspend-ipts-recover \
            --description="KDE Suspend touchscreen recovery" \
            /usr/local/lib/kde-suspend/ipts-resume.sh
        ;;
esac
