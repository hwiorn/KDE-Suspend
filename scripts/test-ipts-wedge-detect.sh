#!/usr/bin/env bash
# Regression test for the THC wedge-detection regex in daemons/ipts-resume.sh.
#
# WHY THIS EXISTS
# ---------------
# The original detector grepped only for 'SET_REPORT command failed'. On this
# machine the QuickSPI driver reports the wedge with several other strings —
# 'Write GET_REPORT command failed', 'Wait Set Report Response timeout',
# 'DMA write failed', 'timeout for waiting TxDMA completion'. None of those
# matched, so wedge detection silently reported 0 errors on resumes that were
# demonstrably wedged (journal, 2026-08-09 15:02:29-30 vs the try-1 log line
# 'touchscreen not ready (try 1/5): ... wedge_errs=0'). Success/failure then
# hinged on virtual-device presence alone, which cannot distinguish a healthy
# THC from one where iptsd is still 6-9s away from its IOCTL timeout.
#
# Every MUST-MATCH line below was copied verbatim from a wedged resume, and
# every MUST-NOT-MATCH line from a resume that recovered successfully. The
# benign set matters as much as the failure set: 'Wrong input report length'
# and 'Runtime PM usage count underflow' appear on BOTH healthy and wedged
# resumes, so matching them would make the recovery loop tear down working
# touch and retry forever.
#
# Usage: scripts/test-ipts-wedge-detect.sh
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAEMON="$HERE/../daemons/ipts-resume.sh"

# Source the daemon for its definitions only; the guard inside stops it before
# the recovery loop runs (this test must never touch real hardware).
KDE_SUSPEND_IPTS_LIB=1 . "$DAEMON" || {
    echo "FAIL: could not source $DAEMON as a library"
    exit 1
}

if [[ -z ${THC_WEDGE_RE:-} ]]; then
    echo "FAIL: \$THC_WEDGE_RE is not defined by $DAEMON"
    exit 1
fi

# Verbatim from journalctl -k on wedged resumes.
MUST_MATCH=(
    'intel_quickspi 0000:00:10.0: Write SET_REPORT command failed, ret = -110'
    'intel_quickspi 0000:00:10.0: Write GET_REPORT command failed, ret = -110'
    'intel_quickspi 0000:00:10.0: Wait Set Report Response timeout, ret:0'
    'intel_quickspi 0000:00:10.0: DMA write failed, ret = -110'
    'intel_quickspi 0000:00:10.0: timeout for waiting TxDMA completion'
)

# Verbatim from resumes where touch came back fine. Some of these also occur
# during a wedge — they carry no signal and must never trigger a retry.
MUST_NOT_MATCH=(
    'intel_quickspi 0000:00:10.0: Receive DIR'
    "intel_quickspi 0000:00:10.0: Can't find wake GPIO resource"
    'intel_quickspi 0000:00:10.0: Wrong input report length: 15'
    'intel_quickspi 0000:00:10.0: Runtime PM usage count underflow!'
    'ACPI: \_SB.PC00.THC0._RST: Excess arguments - Caller passed 1, ACPI requires 0'
    'input: quickspi-hid 045E:0C7F Touchscreen as /devices/pci0000:00/0000:00:10.0/input40'
    'hid-generic 0001:045E:0C7F.0009: input,hidraw0: <UNKNOWN> HID v0.04 Device'
    'PM: suspend exit'
)

fails=0

for line in "${MUST_MATCH[@]}"; do
    if grep -Eq "$THC_WEDGE_RE" <<<"$line"; then
        echo "ok   (wedge detected)  $line"
    else
        echo "FAIL (wedge MISSED)   $line"
        fails=$((fails + 1))
    fi
done

for line in "${MUST_NOT_MATCH[@]}"; do
    if grep -Eq "$THC_WEDGE_RE" <<<"$line"; then
        echo "FAIL (false positive) $line"
        fails=$((fails + 1))
    else
        echo "ok   (ignored)        $line"
    fi
done

echo
if (( fails == 0 )); then
    echo "PASS: ${#MUST_MATCH[@]} wedge signatures detected, ${#MUST_NOT_MATCH[@]} benign lines ignored"
    exit 0
fi
echo "FAIL: $fails case(s)"
exit 1
