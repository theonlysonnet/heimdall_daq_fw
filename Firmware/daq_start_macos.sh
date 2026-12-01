#!/bin/bash
#
#   HeIMDALL DAQ chain start script for macOS (Apple Silicon / Darwin)
#

set -u
cd "$(dirname "$0")"

if [ -x "../.venv/bin/python" ]; then
    PYTHON="../.venv/bin/python"
else
    PYTHON="python3"
fi

IQ_PORT="${HEIMDALL_IQ_PORT:-5500}"
CTRL_PORT="5001"

out_data_iface_type=$(awk -F'=' '/out_data_iface_type/ {gsub (" ", "", $0); print $2}' daq_chain_config.ini)

mkdir -p _data_control _logs
rm -f _logs/*.log

# Ensure ports are free (bounded retries so a third-party listener cannot hang forever)
for attempt in 1 2 3 4 5; do
    port_ready=1
    if lsof -iTCP:"$IQ_PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        port_ready=0
    fi
    if lsof -iTCP:"$CTRL_PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        port_ready=0
    fi
    if [ "$port_ready" -eq 1 ]; then
        break
    fi
    echo "WARN: Ports $IQ_PORT / $CTRL_PORT in use (attempt $attempt/5); stopping existing DAQ..."
    ./daq_stop_macos.sh
    sleep 1
    if [ "$attempt" -eq 5 ]; then
        echo "ERROR: Ports $IQ_PORT or $CTRL_PORT are still in use:"
        lsof -iTCP:"$IQ_PORT" -iTCP:"$CTRL_PORT" -sTCP:LISTEN || true
        exit 1
    fi
done

# (re)create control FIFOs
for fifo in \
    fw_decimator_in bw_decimator_in \
    fw_decimator_out bw_decimator_out \
    fw_delay_sync_iq bw_delay_sync_iq \
    fw_delay_sync_hwc bw_delay_sync_hwc
do
    rm -f "_data_control/$fifo"
    mkfifo "_data_control/$fifo"
done

# Generate FIR filter coefficients
"$PYTHON" fir_filter_designer.py
if [ $? -ne 0 ]; then
    echo "ERROR: fir_filter_designer.py failed. DAQ chain not started!"
    exit 1
fi

echo "Starting Heimdall DAQ Subsystem (macOS, IQ port $IQ_PORT, ctrl port $CTRL_PORT)..."

# Stage 0: rtl_daq -> rebuffer
_daq_core/rtl_daq.out 2> _logs/rtl_daq.log | \
_daq_core/rebuffer.out 0 2> _logs/rebuffer.log &

# Stage 1: Decimator
_daq_core/decimate.out 2> _logs/decimator.log &

# Stage 2: Delay synchronizer
"$PYTHON" _daq_core/delay_sync.py 2> _logs/delay_sync.log &

# Stage 3: Hardware controller (TCP :5001, no sudo needed on macOS)
"$PYTHON" _daq_core/hw_controller.py 2> _logs/hwc.log &

# Stage 4: Output interface
if [ "$out_data_iface_type" = "eth" ]; then
    echo "Output data interface: IQ ethernet server (port $IQ_PORT)"
    HEIMDALL_IQ_PORT="$IQ_PORT" _daq_core/iq_server.out 2> _logs/iq_server.log &
elif [ "$out_data_iface_type" = "shmem" ]; then
    echo "Output data interface: Shared memory"
fi

echo "Heimdall DAQ started. Inspect logs in $(pwd)/_logs/"
