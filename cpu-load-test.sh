#!/usr/bin/env bash
# CPU load test — runs ~80% load across all cores
# Usage: ./cpu-load-test.sh [duration_seconds] [load_percent]
# Ctrl+C to stop early

DURATION="${1:-60}"
LOAD="${2:-80}"
CORES=$(nproc)

echo "CPU load test: ${LOAD}% × ${CORES} cores for ${DURATION}s"
echo "Press Ctrl+C to stop"
echo ""

# Python worker: spin for LOAD% of each 100ms cycle, sleep the rest
python3 - "$DURATION" "$LOAD" "$CORES" <<'PYEOF'
import sys, time, threading

duration  = int(sys.argv[1])
target    = int(sys.argv[2]) / 100.0
n_threads = int(sys.argv[3])

def worker():
    end   = time.time() + duration
    cycle = 0.1          # 100 ms cycle
    busy  = cycle * target
    idle  = cycle - busy
    while time.time() < end:
        t = time.perf_counter()
        while time.perf_counter() - t < busy:
            pass
        time.sleep(idle)

threads = [threading.Thread(target=worker, daemon=True) for _ in range(n_threads)]
for t in threads:
    t.start()
PYEOF

python_pid=$!

cleanup() {
    echo ""
    echo "Stopping..."
    kill "$python_pid" 2>/dev/null
    exit 0
}
trap cleanup SIGINT SIGTERM

# Show live stats while running
for (( t=1; t<=DURATION; t++ )); do
    freq=$(awk '{printf "%.0f", $1/1000}' /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
    max_pct=$(cat /sys/devices/system/cpu/intel_pstate/max_perf_pct 2>/dev/null)
    printf "\r[%3ds/%ds] cpu0: %4d MHz  max_perf_pct: %s%%" "$t" "$DURATION" "$freq" "$max_pct"
    sleep 1
done

echo ""
echo "Done."
