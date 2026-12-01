# macOS (Apple Silicon / `arm64`) Setup Guide — HeIMDALL DAQ Firmware

This guide covers building, running, and troubleshooting **HeIMDALL DAQ Firmware natively on Apple Silicon macOS (`arm64`)** with a KrakenSDR plugged directly into a Mac USB-C / Thunderbolt port — no Linux host, Raspberry Pi, Rosetta 2, or Docker VM required.

> **Verified environment:** Apple M2 MacBook Air (`macOS 26.7.3`, `arm64`), full 5-channel `2.4 MS/s` streaming (`cpi_size = 1048576`), internal noise-source calibration locking into `STATE_TRACK` (`sync_state = 6`) with `0` dropped frames and live client reconnects.

---

## 1. Prerequisites

- **Apple Silicon Mac** (M1/M2/M3/M4, `uname -m` → `arm64`)
- **Xcode Command Line Tools:** `xcode-select --install`
- **Native `arm64` Homebrew** at `/opt/homebrew` ([brew.sh](https://brew.sh))
- **KrakenSDR** powered (`5V / 2.4A+` external USB-C power) and connected to a **dedicated USB-C / Thunderbolt port** on the Mac (avoid sharing a hub with external displays or high-bandwidth Ethernet).

> **Important:** **Never run Heimdall with `sudo` on macOS.** Unlike Linux, macOS does not ship a `dvb_usb_rtl28xxu` kernel driver that hijacks RTL2838 devices, so both `libusb` access and POSIX shared memory work directly in user space. Running as `root` creates root-owned Numba caches and shared memory segments that normal runs cannot unlink.

---

## 2. One-Command Automated Setup (Recommended)

From the root of this repository:

```bash
./setup_macos.sh
```

This idempotent script automatically:
1. Installs native `arm64` Homebrew packages: `cmake`, `libusb`, `zeromq`, `pkg-config`, and `uv`.
2. Clones and builds KrakenRF's custom `librtlsdr` fork (`github.com/krakenrf/librtlsdr`) into `_vendor/librtlsdr/` and copies `librtlsdr.a`, `rtl-sdr.h`, and `rtl-sdr_export.h` into `Firmware/_daq_core/`.
3. Compiles all 4 native `arm64` Heimdall C binaries in `Firmware/_daq_core/` (`rtl_daq.out`, `rebuffer.out`, `decimate.out`, `iq_server.out`), linking macOS's built-in `Accelerate` framework for FIR decimation (no `kfr` or `NE10` required).
4. Creates an isolated Python 3.11 virtual environment at `.venv/` via `uv` with `numpy>=1.26,<2.0`, `scipy`, `numba`, `pyzmq`, and `scikit-rf`.

*(Pass `./setup_macos.sh --skip-brew` if Homebrew packages are already installed.)*

---

## 3. Manual Step-by-Step Setup

If you prefer to run each step manually:

### Step 1: Install Homebrew Packages
```bash
brew install cmake libusb zeromq pkg-config uv
```

### Step 2: Build KrakenRF's Custom `librtlsdr` Fork (`arm64`)
Standard Homebrew `librtlsdr` is **not** a drop-in replacement — KrakenSDR requires KrakenRF's fork for `rtlsdr_set_dithering`, `rtlsdr_set_bias_tee_gpio` (noise-source GPIO), and `rtlsdr_set_sample_freq_correction_f`.

```bash
mkdir -p _vendor
git clone https://github.com/krakenrf/librtlsdr.git _vendor/librtlsdr
mkdir -p _vendor/librtlsdr/build && cd _vendor/librtlsdr/build
cmake .. \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_PREFIX_PATH="$(brew --prefix)"
make -j"$(sysctl -n hw.ncpu)"

# Copy static archive and headers into Firmware/_daq_core/
cp src/librtlsdr.a ../../../Firmware/_daq_core/
cp ../include/rtl-sdr.h ../include/rtl-sdr_export.h ../../../Firmware/_daq_core/
```

### Step 3: Build Heimdall C Core
```bash
cd Firmware/_daq_core
make clean && make
file rtl_daq.out rebuffer.out decimate.out iq_server.out
# Expected: Mach-O 64-bit executable arm64 for all four binaries
```

### Step 4: Create Python 3.11 Virtual Environment
```bash
uv venv --python 3.11 .venv
uv pip install --python .venv/bin/python \
  "numpy>=1.26,<2.0" scipy numba pyzmq scikit-rf
```

---

## 4. Verify USB Enumeration

Before starting the DAQ chain, confirm all 5 KrakenSDR tuners (`1000`–`1004`) are visible:

```bash
./_vendor/librtlsdr/build/src/rtl_test -t
```

Expected output includes:
```text
Found 5 device(s):
  0:  Realtek, RTL2838UHIDIR, SN: 1001
  1:  Realtek, RTL2838UHIDIR, SN: 1002
  2:  Realtek, RTL2838UHIDIR, SN: 1004
  3:  Realtek, RTL2838UHIDIR, SN: 1000
  4:  Realtek, RTL2838UHIDIR, SN: 1003
```
*(macOS enumerates USB devices in arbitrary order, which is completely fine — `rtl_daq.c` maps logical channels `0..4` by EEPROM serial number `1000`–`1004` via `rtlsdr_get_index_by_serial()`.)*

---

## 5. Starting & Stopping Heimdall on macOS

### Start
```bash
cd Firmware
./daq_start_macos.sh
```
Wait **~8–12 seconds** for the internal noise source to complete sample-delay and IQ phase calibration (`STATE_TRACK`, `sync_state = 6`).

### Verify Listening Ports & Processes
```bash
lsof -iTCP:5500 -iTCP:5001 -sTCP:LISTEN
pgrep -fl "_daq_core/"
```
Expected:
- **TCP `:5500`** — `iq_server.out` (calibrated 5-channel `complex64` IQ stream; single client at a time, reconnect-safe)
- **TCP `:5001`** — `hw_controller.py` (remote `FREQ`, `GAIN`, `AGC `, `INIT`, `EXIT` control)

> **Why port `5500` instead of Linux's `5000`?**
> macOS's built-in **AirPlay Receiver** (`ControlCenter`) listens on TCP port `5000` by default. On macOS (`#ifdef __APPLE__`), `iq_server.out` defaults to **`5500`** so you never have to modify macOS System Settings. You can override the IQ port at launch with `HEIMDALL_IQ_PORT=5000 ./daq_start_macos.sh` (if AirPlay Receiver is disabled).

### Stop Cleanly
```bash
cd Firmware
./daq_stop_macos.sh
```
This sends `SIGTERM` for graceful shutdown (canceling USB transfers, turning off the noise-source GPIO, and unlinking POSIX shared memory), falls back to `SIGKILL` after 2 s if needed, and sweeps any leftover `/decimator_*` or `/delay_sync_*` POSIX SHM segments.

---

## 6. Key Differences & Fixes in This macOS Port

All changes are cross-platform (Linux builds and scripts remain intact). For the full internal architecture, IPC map, and line-level engineering rationale behind every fix below, see [**`MACOS_PORTING.md`**](MACOS_PORTING.md).

| Area | macOS Issue Solved | Implementation |
| :--- | :--- | :--- |
| **AirPlay Port `5000`** | `ControlCenter` occupies `*:5000`. | `#ifdef __APPLE__` defaults `IQ_SERVER_PORT` to `5500` in `eth_server.h` (overridable via `HEIMDALL_IQ_PORT`). |
| **FIR Decimator DSP** | `Makefile` dispatched `arm64` to Linux `libNE10`; `<malloc.h>` missing. | Added `decimate_macos` target linking `-framework Accelerate` (`vDSP_desamp` with per-channel state history for `dec > 1`; `dec = 1` bypasses FIR). |
| **`pthread_barrier_t` & Mutex UB** | macOS lacks POSIX barriers; `rtl_daq.c` called `pthread_cond_wait` on an unlocked mutex (instant `EINVAL` busy-spin on Apple `libpthread`). | Generation-safe `__APPLE__` barrier shim, proper `buff_ind_mutex` locking in `rtlsdrCallback` / `main`, and `SIGINT`/`SIGTERM` noise-source-off shutdown. |
| **XNU POSIX SHM & `mmap`** | XNU requires `/`-prefixed names (`<= 31` chars), rejects `ftruncate` on existing SHM (`EINVAL`), and rejects `mmap` past EOF (`MAP_FAILED`, missed by `CHK_ZERO`). | Prefixed SHM names in `sh_mem_util.h`, pre-unlinked in `init_out_sm_buffer`, clamped consumer `mmap` length via `fstat()` with `< 0` / `MAP_FAILED` checks, and unregistered non-owned Python `SharedMemory` segments from `resource_tracker`. |
| **BSD `O_NONBLOCK` FIFO & `signal` Collision** | `fread()` on `O_NONBLOCK` sets sticky BSD `ferror`; global `uint8_t signal` shadowed libc `signal()`. | Unbuffered `read()` in `wait_buff_free()` and renamed global to `static uint8_t ctrl_signal`. |
| **Client Reconnect Stability** | Client disconnect triggered `SIGPIPE` / unchecked `recv() <= 0`, killing `iq_server.out`. | `SIGPIPE` ignored + `SO_NOSIGPIPE`, checked `recv() <= 0` and `TERMINATE` (`255`) bounds, and daemonized `CtrIfaceServer` in `hw_controller.py`. |

---

## 7. Troubleshooting

- **Logs:** Inspect `Firmware/_logs/{rtl_daq,rebuffer,decimator,delay_sync,hwc,iq_server}.log`. For verbose diagnostics, temporarily set `log_level = 2` (`INFO`) in `Firmware/daq_chain_config.ini` (default `5` is `FATAL` only).
- **USB Drops / Bandwidth:** If you ever see `Circular buffer may overrun` or repeated sync resets on a heavily loaded Mac, plug KrakenSDR into its own Thunderbolt/USB-C port or test `sample_rate = 1024000` in `Firmware/daq_chain_config.ini`.
- **macOS Accessory Prompt:** On first plug-in, approve macOS's *"Allow accessory to connect"* prompt if shown.
- **Why no Docker on macOS?** Docker Desktop on macOS runs inside a Linux VM without native raw USB bulk passthrough for 5 RTL-SDR endpoints; `./setup_macos.sh` provides native bare-metal performance with one-command reproducibility.
