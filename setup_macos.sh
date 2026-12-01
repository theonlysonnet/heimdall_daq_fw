#!/bin/bash
#
# One-command native Apple Silicon (arm64) setup for HeIMDALL DAQ Firmware on macOS.
#
# What this script does:
#   1. Verifies native arm64 macOS + Homebrew (/opt/homebrew)
#   2. Installs Homebrew dependencies: cmake, libusb, zeromq, pkg-config, uv
#   3. Clones & compiles KrakenRF's custom librtlsdr fork natively for arm64
#      into _vendor/librtlsdr and copies librtlsdr.a + headers into Firmware/_daq_core/
#   4. Compiles Firmware/_daq_core/ C binaries (linking Apple Accelerate for FIR)
#   5. Creates an isolated arm64 Python 3.11 venv (.venv) via uv
#
# Usage:
#   ./setup_macos.sh             # Full install / rebuild
#   ./setup_macos.sh --skip-brew # Skip Homebrew install step
#

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
VENDOR_DIR="$REPO_ROOT/_vendor"
RTLSDR_DIR="$VENDOR_DIR/librtlsdr"
DAQ_CORE_DIR="$REPO_ROOT/Firmware/_daq_core"
VENV_DIR="$REPO_ROOT/.venv"

SKIP_BREW=0
for arg in "$@"; do
    case "$arg" in
        --skip-brew) SKIP_BREW=1 ;;
        -h|--help)
            sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "Unknown option: $arg (use --help)" >&2
            exit 1
            ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "ERROR: setup_macos.sh is intended for macOS (Darwin). See LINUX_SETUP.md for Linux." >&2
    exit 1
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "arm64" ]; then
    echo "WARN: Detected architecture '$ARCH' (expected Apple Silicon 'arm64'). Proceeding with CMAKE_OSX_ARCHITECTURES=$ARCH."
fi

if [ "$(id -u)" -eq 0 ]; then
    echo "ERROR: Do not run setup_macos.sh with sudo. macOS libusb and POSIX SHM run in user space." >&2
    exit 1
fi

if command -v /opt/homebrew/bin/brew >/dev/null 2>&1; then
    BREW="/opt/homebrew/bin/brew"
elif command -v brew >/dev/null 2>&1; then
    BREW="$(command -v brew)"
else
    echo "ERROR: Homebrew is not installed. Install it from https://brew.sh and re-run." >&2
    exit 1
fi

BREW_PREFIX="$("$BREW" --prefix)"
export PATH="$BREW_PREFIX/bin:$PATH"

echo "=== [1/5] Homebrew dependencies ($BREW_PREFIX) ==="
if [ "$SKIP_BREW" -eq 0 ]; then
    "$BREW" install cmake libusb zeromq pkg-config uv
else
    echo "Skipping Homebrew install (--skip-brew)."
fi

echo "=== [2/5] Building KrakenRF custom librtlsdr ($ARCH) ==="
mkdir -p "$VENDOR_DIR"
if [ ! -d "$RTLSDR_DIR/.git" ]; then
    git clone https://github.com/krakenrf/librtlsdr.git "$RTLSDR_DIR"
else
    echo "Using existing clone at $RTLSDR_DIR"
fi

mkdir -p "$RTLSDR_DIR/build"
(
    cd "$RTLSDR_DIR/build"
    cmake .. \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
        -DCMAKE_PREFIX_PATH="$BREW_PREFIX"
    make -j"$(sysctl -n hw.ncpu)"
)

cp "$RTLSDR_DIR/build/src/librtlsdr.a" "$DAQ_CORE_DIR/"
cp "$RTLSDR_DIR/include/rtl-sdr.h" "$RTLSDR_DIR/include/rtl-sdr_export.h" "$DAQ_CORE_DIR/"
echo "Installed librtlsdr.a and headers into $DAQ_CORE_DIR"

echo "=== [3/5] Compiling Heimdall C core (Firmware/_daq_core) ==="
(
    cd "$DAQ_CORE_DIR"
    make clean
    make
    file rtl_daq.out rebuffer.out decimate.out iq_server.out
)

echo "=== [4/5] Creating Python 3.11 virtual environment ($VENV_DIR) ==="
uv venv --python 3.11 "$VENV_DIR"
uv pip install --python "$VENV_DIR/bin/python" \
    "numpy>=1.26,<2.0" "scipy" "numba" "pyzmq" "scikit-rf"

echo "=== [5/5] Finalizing scripts & verifying ==="
chmod +x "$REPO_ROOT/Firmware/daq_start_macos.sh" "$REPO_ROOT/Firmware/daq_stop_macos.sh"

echo ""
echo "Setup complete!"
echo "Next steps:"
echo "  1. Plug KrakenSDR into a dedicated USB-C port and verify 5 tuners (serials 1000-1004):"
echo "       $RTLSDR_DIR/build/src/rtl_test -t"
echo "  2. Start Heimdall DAQ (no sudo; TCP IQ on :5500, control on :5001):"
echo "       cd $REPO_ROOT/Firmware && ./daq_start_macos.sh"
echo "  3. Stop Heimdall DAQ cleanly:"
echo "       cd $REPO_ROOT/Firmware && ./daq_stop_macos.sh"
