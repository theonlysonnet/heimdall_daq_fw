# Porting Heimdall DAQ Firmware to macOS (Apple Silicon / `arm64`) — Architecture & Engineering Analysis

> [!NOTE]
> **Status: Implemented & Verified Live on Apple M2 (`macOS 26.7.3`, `arm64`)**
> Full 5-channel KrakenSDR streaming at **`2.4 MS/s`** (`cpi_size = 1048576`) with internal noise-source delay & IQ phase calibration (`STATE_TRACK`, `sync_state = 6`, **0 dropped frames**) and reconnect-safe TCP streaming (`:5500` data / `:5001` control) has been implemented and verified end-to-end in this fork.
>
> **Quick Start on macOS** (see [`MACOS_SETUP.md`](MACOS_SETUP.md) for full install instructions):
> ```bash
> # 1. One-command build & Python 3.11 venv setup
> ./setup_macos.sh
>
> # 2. Start Heimdall DAQ (no sudo required; listens on TCP :5500 data / :5001 ctrl)
> cd Firmware
> ./daq_start_macos.sh
>
> # 3. Stop Heimdall DAQ cleanly
> ./daq_stop_macos.sh
> ```
>
> **Additional macOS-Critical Fixes Applied Beyond Original Inventory:**
> - **AirPlay Port `5000` Conflict:** macOS `ControlCenter` (AirPlay Receiver) occupies TCP `:5000`. `eth_server.h` defaults to `5500` under `#ifdef __APPLE__` (overridable via `HEIMDALL_IQ_PORT`).
> - **XNU `mmap` Bounds (`sh_mem_util.c`, `fir_decimate.c`):** Producer/consumer shared-memory size mismatches caused XNU `mmap()` to return `MAP_FAILED` (`EINVAL`), masked by `CHK_ZERO` checking `== NULL`. Fixed `init_in_sm_buffer()` to clamp mapping size via `fstat(shm_fd)` and check `fd < 0` / `ptr == MAP_FAILED`, and fixed `fir_decimate.c`'s `uint8` input size calculation.
> - **Unlocked Mutex in `rtl_daq.c`:** Locked `buff_ind_mutex` around `buff_ind` updates and `pthread_cond_wait` (Apple `libpthread` returns `EINVAL` on unlocked waits) and added a generation counter to the `pthread_barrier_t` shim plus `SIGINT`/`SIGTERM` cleanup that turns off the noise-source GPIO.
> - **BSD `O_NONBLOCK` FIFO & `signal` Symbol Collision (`sh_mem_util.c`):** Replaced buffered `fread()` on non-blocking `bw_ctr_fifo` with unbuffered `read()` (avoiding BSD sticky `FILE*` `ferror` on `EAGAIN`) and renamed global `uint8_t signal` to `static uint8_t ctrl_signal` so it cannot shadow libc `signal()`.
> - **Reconnectable `iq_server.out` & Daemon `hw_controller.py`:** Added `SIGPIPE` ignore + `SO_NOSIGPIPE`, checked `recv() <= 0` and `TERMINATE` (`255`) bounds in `iq_server.c`, set `CtrIfaceServer.daemon = True` in `hw_controller.py`, unregistered non-owned `SharedMemory` segments from `multiprocessing.resource_tracker` in `shmemIface.py`, and installed `scikit-rf` alongside `numpy<2.0`/`scipy`/`numba`/`pyzmq` in `.venv` via `uv`.

This document details the internal architecture of KrakenRF's **Heimdall DAQ Firmware** (`Firmware/`), catalogs every Linux-specific dependency and macOS porting issue found in the codebase, and documents the concrete engineering changes used to run Heimdall **natively on Apple Silicon macOS (`arm64`)** — without Rosetta 2, Docker VMs, or `x86_64` emulation.

---

## 1. Executive Summary & Feasibility

| Dimension | Assessment |
| :--- | :--- |
| **Codebase size** | Small & modular: 5 C programs (`rtl_daq.c`, `rebuffer.c`, `fir_decimate.c`, `iq_server.c`, `sh_mem_util.c`) + 3 Python modules (`delay_sync.py`, `hw_controller.py`, `shmemIface.py`) + startup/shutdown shell scripts. |
| **Compile & launch effort** | **Feasible (~1–2 days).** No Linux kernel module or proprietary Linux driver is required — only POSIX/C compatibility shims, build tweaks, and rebuilding KrakenRF's forked `librtlsdr`. |
| **Biggest risk (non-code)** | **USB bulk transfer stability on macOS (`libusb` → `IOUSBHost`)** when streaming 5 simultaneous RTL2832U dongles at `2.4 MSPS` without Linux's `usbfs_memory_mb=0` and `SCHED_FIFO` real-time scheduling. |
| **Remote DSP alternative** | Downstream TCP IQ clients that only speak Heimdall's `:5000`/`:5001` protocol can already run on macOS against a Linux/Pi Heimdall host over Ethernet/Wi-Fi without porting Heimdall. |

---

## 2. Heimdall DAQ Architecture & IPC Map

Heimdall is a multi-process streaming pipeline where each stage runs as an independent OS process, passing large IQ frames via **double-buffered POSIX shared memory (`_A` / `_B`)** coordinated by **1-byte tokens over named FIFOs** (`_data_control/fw_*` and `_data_control/bw_*`).

```text
                        ┌────────────────────────────────────┐
                        │  KrakenSDR Hardware (5× RTL2838)   │
                        │  USB Bulk IQ + Noise Source GPIO   │
                        └─────────────────┬──────────────────┘
                                          │ custom librtlsdr.a + libusb-1.0
                                          ▼
┌───────────────────┐   ZMQ tcp://*:1130  ┌──────────────────┐
│ hw_controller.py  │◀───────────────────▶│   rtl_daq.out    │
│ (TCP :5001 ctrl)  │                     │ (5 reader thds)  │
└─────────▲─────────┘                     └────────┬─────────┘
          │ Named FIFOs                            │ Unix stdout|stdin pipe
          │ (_data_control/*_delay_sync_hwc)       ▼
          │                               ┌──────────────────┐
          │                               │  rebuffer.out 0  │
          │                               └────────┬─────────┘
          │                                        │ SHM: /decimator_in_{A,B}
          │                                        │ FIFOs: {fw,bw}_decimator_in
          │                                        ▼
          │                               ┌──────────────────┐
          │                               │   decimate.out   │
          │                               │ (uint8→f32, FIR) │
          │                               └────────┬─────────┘
          │                                        │ SHM: /decimator_out_{A,B}
          │                                        │ FIFOs: {fw,bw}_decimator_out
          │                                        ▼
          └──────────────────────────────▶┌──────────────────┐
                                          │  delay_sync.py   │
                                          │ (Python/Numba)   │
                                          └────────┬─────────┘
                                                   │ SHM: /delay_sync_iq_{A,B}
                                                   │ FIFOs: {fw,bw}_delay_sync_iq
                                                   ▼
                                          ┌──────────────────┐
                                          │  iq_server.out   │
                                          │ (TCP :5500 macOS │
                                          │  / :5000 Linux)  │
                                          └────────┬─────────┘
                                                   │ 1024-byte IQHeader + float32 IQ
                                                   ▼
                                          External TCP IQ Client
```

### Component Breakdown (`Firmware/`)
| File | Language | Role | External Libraries |
| :--- | :--- | :--- | :--- |
| `_daq_core/rtl_daq.c` | C | Opens all 5 KrakenSDR tuners by EEPROM serial (`1000`–`1004`), synchronizes startup with a barrier, streams raw `uint8` IQ blocks to `stdout`, and handles ZMQ control (`tcp://*:1130`) for freq/gain/noise-source GPIO. | `pthread`, `libzmq`, custom `librtlsdr.a`, `libusb-1.0` |
| `_daq_core/rebuffer.c` | C | Reads raw IQ blocks from `stdin`, assembles fixed CPI frames (`cpi_size = 1048576`) with a 1024-byte `iq_header_struct`, writes to `/decimator_in_{A,B}`. | `sh_mem_util.c`, `-lm` (`-lrt` on Linux) |
| `_daq_core/fir_decimate.c` | C | Converts `uint8` IQ to `float32` (`(x - 127.5)/127.5`), optionally applies FIR decimation if `decimation_ratio > 1`, writes to `/decimator_out_{A,B}`. | `sh_mem_util.c`, `Accelerate` (macOS) / `libkfr_capi` (Linux x86_64) / `libNE10` (Linux ARM) |
| `_daq_core/delay_sync.py` | Python | Cross-correlates internal noise-source calibration frames to measure integer/fractional sample offsets & per-channel phase/amplitude offsets, compensates IQ frames, writes to `/delay_sync_iq_{A,B}`. | `numpy`, `scipy`, `numba`, `scikit-rf`, `multiprocessing.shared_memory` |
| `_daq_core/hw_controller.py` | Python | Bridges calibration requests from `delay_sync.py` and external TCP `:5001` `FREQ`/`GAIN` commands to `rtl_daq.out` over ZMQ `:1130`. | `pyzmq`, `numpy`, `socket` |
| `_daq_core/iq_server.c` | C | Reads calibrated `float32` frames from `/delay_sync_iq_{A,B}` and serves them over TCP (`:5500` macOS / `:5000` Linux, single client at a time). | `sh_mem_util.c`, `eth_server.h` |
| `_daq_core/sh_mem_util.c` / `.h` | C | POSIX `shm_open`/`ftruncate`/`mmap` + named FIFO handshake (`INIT_READY=10`, `A_BUFF_READY=1`, `B_BUFF_READY=2`, `TERMINATE=255`). | `<sys/mman.h>`, `<fcntl.h>` |
| `_daq_core/shmemIface.py` | Python | Python mirror of `sh_mem_util.c` using `multiprocessing.shared_memory` and `os.open`/`os.read`/`os.write` on `_data_control/*` FIFOs. | stdlib + `numpy` |
| `fir_filter_designer.py` | Python | Generates `_data_control/fir_coeffs.txt` from `daq_chain_config.ini` before startup. | `numpy`, `scipy` |
| `daq_start_macos.sh` / `daq_stop_macos.sh` | Bash | Non-root macOS startup/shutdown scripts replacing Linux `sysctl`/`chrt`/`pkill -64`. | POSIX/macOS `lsof`, `mkfifo`, `pkill` |

---

## 3. Complete Inventory of macOS Porting Issues

### A. Hard Compile / Link Blockers (Won't Build on macOS As-Is)

1. **Missing `pthread_barrier_t` on macOS (`_daq_core/rtl_daq.c`)**
   - `rtl_daq.c` uses `pthread_barrier_t`, `pthread_barrier_init`, and `pthread_barrier_wait` to align all 5 RTL-SDR reader threads at startup.
   - macOS (`Darwin` / Apple `libpthread`) **does not implement POSIX barriers** (they are optional in POSIX). Compilation fails immediately without an `#ifdef __APPLE__` shim (which must include a generation counter to guard against spurious wakeups).

2. **Linux-Only `<malloc.h>` Header (`_daq_core/fir_decimate.c`)**
   - `#include <malloc.h>` does not exist on macOS (standard `malloc`/`calloc`/`free` live in `<stdlib.h>`).

3. **Linux-Only `-lrt` Linker Flag (`_daq_core/Makefile`)**
   - `rebuffer`, `decimate_*`, and `iq_server` link with `-lrt`. macOS has no `librt` — POSIX shared memory and timers are built directly into `libSystem`.

4. **DSP Library & ARM64 Architecture Dispatch (`_daq_core/Makefile` & `fir_decimate.c`)**
   - Upstream `Makefile` checks `ifeq ($(HOST_ARCH), x86_64)` → links `libkfr_capi`; `else` → compiles with `-DARM_NEON` and links Linux ARM `libNE10`.
   - On Apple Silicon (`uname -m` = `arm64`), the `else` branch triggers and fails trying to link Linux `libNE10`. On macOS, linking Apple's built-in `-framework Accelerate` (`vDSP_desamp`) avoids building any third-party DSP library.
   - `-march=native` should be omitted on Apple Clang in favor of `-O2` (or `-mcpu=apple-m2`).

5. **Prebuilt / Custom KrakenRF `librtlsdr.a` (`_daq_core/librtlsdr.a`)**
   - Standard Homebrew `librtlsdr` is **not** a drop-in replacement — KrakenSDR relies on KrakenRF's fork (`https://github.com/krakenrf/librtlsdr`) for dithering control, noise-source GPIO toggling (`rtlsdr_set_bias_tee_gpio`), and fractional sample-rate correction (`rtlsdr_set_sample_freq_correction_f`). It must be compiled natively for **`arm64` macOS** from source against Homebrew `libusb` (`/opt/homebrew`).

---

### B. Runtime IPC, Threading & Shared Memory Blockers (Fail, Crash, or Hang at Launch)

6. **POSIX `shm_open` Naming & Leading `/` Rules (`sh_mem_util.h`, `sh_mem_util.c`)**
   - Linux accepts `shm_open("decimator_in_A", ...)` without a leading `/`, whereas macOS XNU strictly requires a leading `/` (`"/decimator_in_A"`) and enforces a **31-character limit (`PSHMNAMLEN = 31`)**.
   - `GEN_FRAME_SM_NAME_A` (`"HEIMDALL_DAQ_FW_GEN_STD_FRAME_A"`) was 31 chars without `/` (32 with `/`), so it is shortened to `"/heimdall_gen_std_frame_A"`.

7. **`ftruncate()` `EINVAL` on Existing Segments & Consumer `mmap` Oversizing (`sh_mem_util.c`, `fir_decimate.c`, `iq_server.c`)**
   - On macOS, calling `ftruncate()` on an already-sized shared memory object returns `EINVAL`. `init_out_sm_buffer()` must call `shm_unlink()` before `shm_open(O_CREAT | O_RDWR)`.
   - Upstream `fir_decimate.c` requested a 4× oversized mapping on `decimator_in` and `iq_server.c` requested an 8× oversized mapping on `delay_sync_iq`. Linux `/dev/shm` allows `mmap` past EOF, while XNU rejects it with `MAP_FAILED` (`EINVAL`) — which upstream's `CHK_ZERO` (`== NULL`) failed to catch. `init_in_sm_buffer()` clamps mapping length with `fstat()` and checks `fd < 0` / `ptr == MAP_FAILED`.

8. **Unlocked Mutex Passed to `pthread_cond_wait` (`rtl_daq.c`)**
   - Upstream `rtl_daq.c` called `pthread_cond_wait(&buff_ind_cond, &buff_ind_mutex)` without holding `buff_ind_mutex`. On Apple `libpthread`, this returns `EINVAL` immediately and turns the main loop into a 100% CPU busy-spin race. Locking `buff_ind_mutex` around `buff_ind++` and the predicate wait loop fixes this cleanly.

9. **BSD `O_NONBLOCK` `FILE*` Sticky Error & Global `signal` Symbol Collision (`sh_mem_util.c`)**
   - Mixing `O_NONBLOCK` with `fread()` sets a sticky `ferror` flag on BSD `FILE*` on `EAGAIN`; switching `wait_buff_free()` to unbuffered `read()` avoids it.
   - Upstream declared a global `uint8_t signal;` in `sh_mem_util.c`, which shadowed libc `signal()` when linking `iq_server.out` and caused `SIGBUS` on ARM64; renaming to `static uint8_t ctrl_signal;` resolves the collision.

10. **Python `multiprocessing.shared_memory` & `resource_tracker` (`shmemIface.py`)**
    - Apple Silicon rounds POSIX SHM segment sizes to **16 KB pages** (`16384` B), so opening existing segments for cleanup must omit `size=`.
    - Non-owned segments opened in `inShmemIface` must be unregistered via `resource_tracker.unregister(shm._name, "shared_memory")` so Python does not unlink C-owned segments on exit.

11. **macOS AirPlay Receiver Port `5000` Conflict & Reconnect `SIGPIPE` (`eth_server.h`, `iq_server.c`)**
    - macOS `ControlCenter` (AirPlay Receiver) listens on `*:5000` by default. Defaulting `IQ_SERVER_PORT` to `5500` on `#ifdef __APPLE__` avoids the collision.
    - Ignoring `SIGPIPE`, setting `SO_NOSIGPIPE`, checking `recv() <= 0`, and checking `active_buff_ind == TERMINATE` allow clients to disconnect and reconnect without restarting Heimdall.

---

### C. Shell Script & Linux OS Interface Blockers (`daq_start_sm.sh` & `daq_stop.sh`)

12. **Linux Real-Time Signals (`kill -64` / `pkill -64`)**
    - macOS only defines signals `1`–`31` (no POSIX real-time signals). `daq_stop_macos.sh` uses `SIGTERM` (`-TERM`) with a graceful wait and `SIGKILL` fallback, plus POSIX SHM cleanup.

13. **Linux-Only Kernel & Scheduler Commands in `daq_start_sm.sh`**
    - `sysctl kernel.sched_rt_runtime_us=-1`, `/sys/module/usbcore/parameters/usbfs_memory_mb`, `/proc/sys/vm/drop_caches`, `chrt -f 99`, and `sudo` for Raspberry Pi I2C (`hw_controller.py`) do not apply on macOS and are removed in `daq_start_macos.sh`.

14. **Python / Numba Environment on `osx-arm64`**
    - Linux Conda scripts pin Intel x86-only `blas=*=mkl` and `icc_rt` on Python 3.9.7. On Apple Silicon, native `arm64` Python 3.11 via `uv` (`numpy>=1.26,<2.0`, `scipy`, `numba`, `pyzmq`, `scikit-rf`) installs cleanly with prebuilt wheels.

---

### D. Hardware & Runtime Considerations on Apple Silicon

15. **5× Simultaneous RTL-SDR USB Bulk Transfers Under macOS `IOUSBHost` + `libusb`**
    - At `2.4 MSPS` × 2 bytes/sample × 5 channels, KrakenSDR streams **~24 MB/s** of continuous async USB bulk transfers across 5 logical USB 2.0 devices behind its internal USB hub.
    - Plugging KrakenSDR into a **dedicated Thunderbolt/USB-C port** on the Mac (separate XHCI controller from displays/Ethernet) achieved **0 dropped frames** at full `2.4 MS/s` on an M2 MacBook Air. For heavily loaded hosts or narrowband applications, stepping down to `sample_rate = 1024000` cuts USB bandwidth by >2.3×.

16. **USB Permissions & Enumeration Order**
    - macOS does not ship a `dvb_usb_rtl28xxu` TV driver, so no `modprobe` blacklist, `udev` rules, or `sudo` are needed.
    - macOS enumerates the 5 USB devices in arbitrary order, which `rtl_daq.c` handles deterministically via `rtlsdr_get_index_by_serial()` (`1000`–`1004`).

---

## 4. Bring-Up & Validation Sequence

1. **Automated Build:** Run `./setup_macos.sh` (see [`MACOS_SETUP.md`](MACOS_SETUP.md) for manual steps).
2. **USB Enumeration:** Run `./_vendor/librtlsdr/build/src/rtl_test -t` and confirm all 5 KrakenSDR tuners report serials `1000`–`1004` without `LIBUSB_ERROR_ACCESS` or `LIBUSB_ERROR_BUSY`.
3. **Live DAQ Bring-Up:** Start `cd Firmware && ./daq_start_macos.sh`, wait ~8–12 s, and verify listeners with `lsof -iTCP:5500 -iTCP:5001 -sTCP:LISTEN`.
4. **Client Verification:** Connect an external TCP IQ client to `127.0.0.1:5500` (data) and `127.0.0.1:5001` (control), send `INIT` / `FREQ` / `GAIN`, and confirm `frame_type == 0`, `delay_sync_flag == 1`, `iq_sync_flag == 1`, `sync_state == 6`, and consecutive `cpi_index` increments with zero drops. Disconnect and reconnect once to verify `iq_server.out` stays up across client sessions.
5. **Clean Shutdown:** Run `cd Firmware && ./daq_stop_macos.sh` and confirm zero lingering `_daq_core/` processes or POSIX SHM segments.

---

## 5. Remote Linux Alternative (Zero Porting Needed for Clients)

If you prefer keeping the KrakenSDR attached to a **Raspberry Pi 4/5** or **Ubuntu Linux** host:
- Run Heimdall on Linux with `out_data_iface_type = eth` (`:5000` and `:5001` bind to `0.0.0.0`).
- Connect your downstream macOS DSP client remotely to `<linux-host-ip>:5000` and `<linux-host-ip>:5001` over Ethernet or Wi-Fi.
