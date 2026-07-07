#!/usr/bin/env bash
# Configure XournalPP's input stabilizer to compensate for the Surface pen's
# fixed ~66Hz report rate (choppy curves + end-of-stroke "hook"). The pen data
# arrives from the THC controller at a fixed 15ms/frame and cannot be raised
# from userspace (not power/CPU/kernel/iptsd tunable), so we smooth downstream.
#
# XournalPP overwrites settings.xml on exit, so this refuses to run while it is
# open. Idempotent (sets specific <property> values via sed); backs up once to
# settings.xml.kde-suspend.bak on first change.
#
# Usage: xpp-stabilizer.sh {inertia|averaging|off|restore|show}
#   inertia   Preprocessing=Inertia  (best for handwriting + curves, no lag)
#   averaging Arithmetic mean buffer (very smooth curves but laggy — poor for text)
#   off       disable stabilizer
#   restore   revert to the pre-change backup
#   show      print current stabilizer values (default)
#
# Env overrides: XPP_SETTINGS, XPP_MASS, XPP_DRAG, XPP_BUFFER
set -u

FILE="${XPP_SETTINGS:-$HOME/.config/xournalpp/settings.xml}"
BAK="$FILE.kde-suspend.bak"
ACTION="${1:-show}"
MASS="${XPP_MASS:-5}"
DRAG="${XPP_DRAG:-0.5}"
BUFFER="${XPP_BUFFER:-12}"

show(){ grep -E 'stabilizer(AveragingMethod|Preprocessor|Buffersize|Mass|Drag|FinalizeStroke|CuspDetection)' "$FILE" 2>/dev/null | sed 's/^ *//'; }

# settings.xml only exists once XournalPP has run at least once.
if [ ! -f "$FILE" ]; then
    echo "  XournalPP settings not found ($FILE) — run XournalPP once, then re-apply. Skipping."
    exit 0
fi

if [ "$ACTION" != "show" ] && pgrep -x xournalpp >/dev/null 2>&1; then
    echo "  !! XournalPP is running — it rewrites settings.xml on exit."
    echo "     Close XournalPP, then re-run:  make install-xournalpp-conf"
    echo "     (skipped, config left unchanged)"
    exit 0
fi

setprop(){ # name value  — set value of an existing <property>, or append if absent
    if grep -q "<property name=\"$1\"" "$FILE"; then
        sed -i -E "s|(<property name=\"$1\" value=\")[^\"]*(\"/>)|\1$2\2|" "$FILE"
    else
        sed -i "s|</settings>|  <property name=\"$1\" value=\"$2\"/>\n</settings>|" "$FILE"
    fi
}

case "$ACTION" in
    show)
        echo "  Current XournalPP stabilizer:"; show; exit 0 ;;
    restore)
        if [ -f "$BAK" ]; then cp -f "$BAK" "$FILE"; echo "  Restored from $BAK"; else
            echo "  No backup ($BAK) — nothing to restore."; fi
        exit 0 ;;
    inertia|averaging|off)
        [ -f "$BAK" ] || cp "$FILE" "$BAK" ;;
    *)
        echo "Usage: $0 {inertia|averaging|off|restore|show}"; exit 1 ;;
esac

case "$ACTION" in
    inertia)   # 2 = Inertia preprocessor, 0 = no averaging
        setprop stabilizerPreprocessor 2
        setprop stabilizerAveragingMethod 0
        setprop stabilizerMass "$MASS"
        setprop stabilizerDrag "$DRAG"
        setprop stabilizerFinalizeStroke true
        echo "  Applied: Inertia (Mass=$MASS, Drag=$DRAG), Finalize=ON" ;;
    averaging) # 1 = Arithmetic mean, 0 = no preprocessor
        setprop stabilizerAveragingMethod 1
        setprop stabilizerPreprocessor 0
        setprop stabilizerBuffersize "$BUFFER"
        setprop stabilizerFinalizeStroke true
        echo "  Applied: Arithmetic averaging (Buffer=$BUFFER), Finalize=ON" ;;
    off)
        setprop stabilizerAveragingMethod 0
        setprop stabilizerPreprocessor 0
        echo "  Stabilizer disabled." ;;
esac
show
