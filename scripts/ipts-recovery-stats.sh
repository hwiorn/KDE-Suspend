#!/usr/bin/env bash
# Summarise touchscreen-recovery outcomes from the journal, grouped by the
# pre-reload settle delay (KDE_SUSPEND_IPTS_S_PRE).
#
# This exists to answer one question with data instead of intuition: the
# recovery reloads intel_quickspi ~1.3s after resume, and historically only
# ~44% of resumes recovered on that first reload — the rest needed a second or
# third, costing 15-30s of dead touch. The hypothesis is that reloading the
# driver before the THC's power/ACPI state has settled is itself what makes
# try 1 fail. To test it, raise the settle delay (make ipts-settle SECS=4),
# collect a handful of resumes, and compare the try-1 rate per delay here.
#
# Usage: scripts/ipts-recovery-stats.sh [journalctl --since arg]
#        scripts/ipts-recovery-stats.sh "-14 days"
set -u

SINCE="${1:--30 days}"

journalctl --no-pager -o cat -t kde-suspend-ipts --since "$SINCE" 2>/dev/null |
awk '
function bucket(p) { return (p == "" ? "legacy(pre unknown)" : "pre=" p "s") }

# New format: touchscreen recovered (try 2/5, pre=0s, 18s since resume) node=hidraw0
/touchscreen recovered/ {
    try = ""; pre = ""; secs = ""
    if (match($0, /try [0-9]+/))        { try  = substr($0, RSTART+4, RLENGTH-4) }
    if (match($0, /pre=[0-9.]+s/))      { pre  = substr($0, RSTART+4, RLENGTH-5) }
    if (match($0, /, [0-9]+s since/))   { secs = substr($0, RSTART+2, RLENGTH-8) }
    b = bucket(pre)
    runs[b]++; tries[b] += try
    if (try == 1) ok1[b]++
    if (secs != "") { dead[b] += secs; deadn[b]++ }
    seen[b] = 1
    next
}
/touchscreen recovery FAILED/ {
    pre = ""
    if (match($0, /pre=[0-9.]+s/)) { pre = substr($0, RSTART+4, RLENGTH-5) }
    b = bucket(pre)
    runs[b]++; failed[b]++; seen[b] = 1
    next
}
/touchscreen not ready/ {
    if (match($0, /reason=[^ ]+( [^ ]+)*/)) {
        r = $0; sub(/.*reason=/, "", r); sub(/ node=.*/, "", r)
        reason[r]++
    }
    next
}
END {
    n = 0
    for (b in seen) {
        n++
        printf "%s\n", b
        printf "  runs                : %d\n", runs[b]
        printf "  recovered on try 1  : %d  (%.0f%%)\n", ok1[b], runs[b] ? 100*ok1[b]/runs[b] : 0
        printf "  needed 2+ reloads   : %d\n", runs[b] - ok1[b] - failed[b]
        printf "  gave up entirely    : %d\n", failed[b]
        # NOTE: this is when the script COMMITTED to a verdict, not when touch
        # became usable. It includes the ~S_HEALTH_WATCH (10s) confirmation
        # window, during which touch is already live on the good path. Compare
        # it across delays, never against the legacy bucket.
        if (deadn[b]) printf "  mean verdict time   : %.1fs (incl. ~10s health watch, n=%d)\n", dead[b]/deadn[b], deadn[b]
        printf "\n"
    }
    if (n == 0) { print "No recovery runs in the selected window."; exit }
    if (length(reason)) {
        print "failure reasons (new-format logs only):"
        for (r in reason) printf "  %-45s %d\n", r, reason[r]
    }
}
'
