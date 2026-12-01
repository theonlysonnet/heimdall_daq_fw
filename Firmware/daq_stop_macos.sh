#!/bin/bash
#
#   HeIMDALL DAQ chain stop script for macOS (Apple Silicon / Darwin)
#

set -u
cd "$(dirname "$0")"

if [ -x "../.venv/bin/python" ]; then
    PYTHON="../.venv/bin/python"
else
    PYTHON="python3"
fi

echo "Shutting down Heimdall DAQ chain (macOS)..."

PROCS=(
    "_daq_core/rtl_daq.out"
    "_daq_core/rebuffer.out"
    "_daq_core/decimate.out"
    "_daq_core/delay_sync.py"
    "_daq_core/hw_controller.py"
    "_daq_core/iq_server.out"
)

for proc in "${PROCS[@]}"; do
    pkill -TERM -f "$proc" 2>/dev/null || true
done

# Wait up to 2 seconds for graceful shutdown
for _ in 1 2 3 4; do
    alive=0
    for proc in "${PROCS[@]}"; do
        if pgrep -f "$proc" >/dev/null 2>&1; then
            alive=1
            break
        fi
    done
    if [ "$alive" -eq 0 ]; then
        break
    fi
    sleep 0.5
done

# Force-kill any stragglers
for proc in "${PROCS[@]}"; do
    pkill -KILL -f "$proc" 2>/dev/null || true
done

# Unlink any leftover POSIX shared memory objects
"$PYTHON" - << 'EOF' 2>/dev/null || true
from multiprocessing import shared_memory
for name in (
    "decimator_in_A", "decimator_in_B",
    "decimator_out_A", "decimator_out_B",
    "delay_sync_iq_A", "delay_sync_iq_B",
    "delay_sync_hwc_A", "delay_sync_hwc_B",
):
    try:
        shm = shared_memory.SharedMemory(name=name, create=False)
        shm.close()
        shm.unlink()
    except FileNotFoundError:
        pass
EOF

echo "Heimdall DAQ chain stopped."
