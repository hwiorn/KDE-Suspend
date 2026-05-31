#!/bin/sh
# KDE Suspend - Hibernate guard
# Locks active sessions before hibernate image is saved.
#
# Problem: when suspend-then-hibernate's RTC alarm fires, the system briefly
# wakes from s2idle, KDE shows the lock screen, and the user can enter their
# password — but systemd is simultaneously saving the hibernate image.
# This hook locks all sessions first so the saved image always contains a
# locked session, and the user is not misled into thinking they can resume.

case "$1/$2" in
    pre/hibernate)
        loginctl lock-sessions 2>/dev/null || true
        # Allow 1s for the lock to propagate before the image is written
        sleep 1
        ;;
esac
