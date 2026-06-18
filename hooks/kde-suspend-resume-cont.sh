#!/bin/sh
# KDE Suspend - guarantee SIGCONT of frozen apps on every resume.
#
# kde-suspend freezes (SIGSTOP) non-KDE CPU-heavy processes when the screen
# turns off on battery, recording their PIDs in
#   /run/user/<uid>/kde-suspend/{lid,screen,focus}-stopped-pids
# Normally the user daemon un-freezes them when it sees the screen come back
# on (DPMS off->on edge). But across suspend-then-hibernate the frozen tasks
# are written into the hibernate image in the T (stopped) state, and the
# user-space DPMS poller's prev_off is restored from that same image. If the
# post-resume on-edge is missed (panel already reads "on", KWin re-inits the
# DRM outputs, or the 2s poll straddles the transition) resume_all never runs,
# every frozen app stays stopped, and the whole desktop appears frozen --
# only a reboot recovers it.
#
# This system-sleep 'post' hook fires deterministically on every resume and
# SIGCONTs every recorded PID, then clears the state files. It is the safety
# net; the daemon's own screen-on resume path still handles the normal case
# (a double CONT is harmless). Truncating the files (root) preserves their
# user ownership so the daemon can keep appending.
case "$1" in
    post)
        for dir in /run/user/*/kde-suspend; do
            [ -d "$dir" ] || continue
            for f in "$dir"/*-stopped-pids; do
                [ -f "$f" ] || continue
                while read -r pid; do
                    [ -n "$pid" ] && kill -CONT "$pid" 2>/dev/null
                done < "$f"
                : > "$f"
            done
        done
        ;;
esac
