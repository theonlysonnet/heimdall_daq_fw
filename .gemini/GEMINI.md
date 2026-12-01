# HeIMDALL DAQ Firmware (macOS Apple Silicon Fork)

Fork of `krakenrf/heimdall_daq_fw` maintained at `theonlysonnet/heimdall_daq_fw` (GNU GPL v3).
Diverges from upstream by adding native **macOS Apple Silicon (`arm64`)** support while keeping Linux (`x86_64` / `aarch64`) builds intact.

## Pipeline Architecture (`Firmware/`)

6-process double-buffered POSIX shared memory (`_A` / `_B`) + named FIFO (`Firmware/_data_control/{fw,bw}_*`) streaming chain:

1. `_daq_core/rtl_daq.c` (`rtl_daq.out`): Opens 5 KrakenSDR RTL2838 tuners by EEPROM serial (`1000`–`1004`) via KrakenRF's custom `librtlsdr.a` + `libusb-1.0`, toggles noise-source GPIO on tuner `1000`, handles ZMQ control (`tcp://*:1130`), and streams raw `uint8` IQ blocks to `stdout`.
2. `_daq_core/rebuffer.c` (`rebuffer.out 0`): Reads `stdin`, assembles fixed CPI frames (`cpi_size = 1048576`) with 1024-byte `iq_header_struct`, writes to `/decimator_in_{A,B}`.
3. `_daq_core/fir_decimate.c` (`decimate.out`): Converts `uint8` IQ to `float32` (`decimation_ratio = 1` bypasses FIR; `dec > 1` uses Apple `Accelerate` `vDSP_desamp` on macOS, `libkfr_capi` on Linux x86_64, `libNE10` on Linux ARM), writes to `/decimator_out_{A,B}`.
4. `_daq_core/delay_sync.py`: Numba/SciPy cross-correlation calibrator that drives integer + fractional sample-delay compensation (`rtlsdr_set_sample_freq_correction_f`) and per-channel IQ phase/amplitude corrections, writes calibrated `complex64` frames to `/delay_sync_iq_{A,B}` and `/delay_sync_hwc_{A,B}`.
5. `_daq_core/hw_controller.py`: Noise-source calibration state machine + TCP control server on **`:5001`** (`INIT`, `FREQ`, `GAIN`, `AGC `, `STHU`, `EXIT` → `FNSD`) forwarding commands to `rtl_daq.out` via ZMQ `:1130`.
6. `_daq_core/iq_server.c` (`iq_server.out`): Single-client TCP IQ server (**`:5500`** default on macOS, **`:5000`** on Linux, overridable via `HEIMDALL_IQ_PORT`) serving 1024-byte `IQHeader` + channel-major `complex64` IQ (`"streaming"` → `"IQDownload"` loop).

## Key Files
- `setup_macos.sh`: One-command Apple Silicon setup (Homebrew deps, `krakenrf/librtlsdr` build into `_vendor/librtlsdr`, `_daq_core` build, `uv` `.venv`).
- `Firmware/daq_start_macos.sh` & `Firmware/daq_stop_macos.sh`: Non-root macOS launch/shutdown scripts.
- `Firmware/daq_chain_config.ini`: Active config (`gain = 254`, `adpis_gains_init = 254,254,254,254,254`, `out_data_iface_type = eth`, `sample_rate = 2400000`, `cpi_size = 1048576`, `decimation_ratio = 1`).
- `MACOS_SETUP.md` & `LINUX_SETUP.md`: Platform-specific build and run guides.

## Critical macOS (`arm64`) Invariants — Do Not Break
1. **POSIX SHM Names (`sh_mem_util.h`):** Every `*_SM_NAME_{A,B}` MUST start with `/` and be `<= 30` chars (`PSHMNAMLEN = 31` on XNU) so C matches Python `multiprocessing.shared_memory.SharedMemory`.
2. **XNU `ftruncate` & `mmap` (`sh_mem_util.c`):** Always `shm_unlink()` before `shm_open(O_CREAT)` in `init_out_sm_buffer()`, always clamp consumer mapping length via `fstat()` in `init_in_sm_buffer()`, and check `fd < 0` and `ptr == MAP_FAILED` (never `== 0`).
3. **No Global `signal` Symbol (`sh_mem_util.c`):** Keep `static uint8_t ctrl_signal` — naming a global `signal` shadows libc `signal()` and causes `SIGBUS` on ARM64.
4. **Non-Blocking FIFO Reads (`sh_mem_util.c`):** Keep unbuffered `read()` in `wait_buff_free()`; `fread()` on `O_NONBLOCK` sets sticky BSD `ferror` on `EAGAIN`.
5. **Mutex & Barrier Safety (`rtl_daq.c`):** Hold `buff_ind_mutex` around `buff_ind++` and `pthread_cond_wait` (never around the 512 KB `memcpy`), keep the generation-counted `__APPLE__` `pthread_barrier_t` shim, and disable noise-source GPIO on `SIGINT`/`SIGTERM`.
6. **Port `5500` & Reconnect Safety (`eth_server.h`, `iq_server.c`):** macOS AirPlay Receiver (`ControlCenter`) occupies TCP `:5000`. Keep `IQ_SERVER_PORT = 5500` under `#ifdef __APPLE__`, `SIGPIPE` ignored + `SO_NOSIGPIPE`, `recv() <= 0` guard, and `active_buff_ind == TERMINATE` check.
7. **Python SHM & Venv (`shmemIface.py`, `.venv/`):** Never pass `size=` when opening existing `SharedMemory(..., create=False)` (Apple Silicon uses 16 KB pages), always `resource_tracker.unregister()` non-owned segments in `inShmemIface`, and keep `numpy>=1.26,<2.0` + `scikit-rf` in `.venv`.
8. **Never use `sudo` on macOS:** Both `libusb` and POSIX SHM run in user space; root runs pollute `__pycache__` / Numba caches and kernel SHM ownership.
9. **Preserve Linux Compatibility:** Guard macOS-only code with `#ifdef __APPLE__` and keep `Makefile` Linux `x86_64` / `arm_neon` targets and `daq_start_sm.sh` / `daq_stop.sh` working.

## Build & Run Commands (macOS)
```bash
# Build C core after editing Firmware/_daq_core/*
cd Firmware/_daq_core && make clean && make

# Start / stop DAQ (no sudo)
cd Firmware && ./daq_start_macos.sh
cd Firmware && ./daq_stop_macos.sh

# Check listeners & logs
lsof -iTCP:5500 -iTCP:5001 -sTCP:LISTEN
ls -la Firmware/_logs/
```
