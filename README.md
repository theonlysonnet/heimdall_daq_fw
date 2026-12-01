# HeIMDALL DAQ Firmware (macOS Apple Silicon + Linux Fork)

Coherent multichannel data acquisition and phase/delay calibration firmware for **KrakenSDR** (5× RTL2838) and compatible coherent RTL-SDR arrays.

> **Fork Notice (Modified 2026-12-01):**
> This repository (`theonlysonnet/heimdall_daq_fw`) is a modified fork of upstream [**`krakenrf/heimdall_daq_fw`**](https://github.com/krakenrf/heimdall_daq_fw) licensed under the **GNU General Public License v3.0** ([`LICENSE`](LICENSE)).
>
> **How this fork diverges from upstream:**
> - Adds **native macOS Apple Silicon (`arm64`) support** so a KrakenSDR can plug directly into a Mac's USB-C port at full `2.4 MS/s` with zero Linux host, Raspberry Pi, Rosetta 2, or Docker VM.
> - Replaces Linux-only `libNE10`/`libkfr_capi` on macOS with Apple's built-in **`Accelerate`** (`vDSP_desamp`) framework, adds a generation-safe `pthread_barrier_t` shim and proper `buff_ind_mutex` locking, fixes XNU POSIX shared-memory (`/`-prefix, `fstat`-clamped `mmap`, `MAP_FAILED` checks) and BSD `O_NONBLOCK` FIFO handling, and adds reconnect-safe TCP streaming on default port **`5500`** on macOS (avoiding macOS AirPlay Receiver on `:5000`).
> - Provides one-command macOS installation (`./setup_macos.sh`) and non-root start/stop scripts (`Firmware/daq_start_macos.sh`, `Firmware/daq_stop_macos.sh`).
> - Preserves full **Linux (`x86_64` / `aarch64`)** build and runtime compatibility.

---

## Architecture Overview

Heimdall runs as a 6-process streaming pipeline linked by double-buffered POSIX shared memory and named FIFOs:

```text
KrakenSDR (5× RTL2838 USB)
  └─▶ rtl_daq.out ─▶ rebuffer.out ─▶ decimate.out ─▶ delay_sync.py ─▶ iq_server.out (TCP :5500 macOS / :5000 Linux)
                                                           └─────────▶ hw_controller.py (TCP :5001 control)
```

---

## Quickstart

### macOS (Apple Silicon / `arm64`)
Requires Xcode Command Line Tools and native Homebrew (`/opt/homebrew`). **Do not run with `sudo` on macOS.**

```bash
# 1. One-command build (Homebrew deps, KrakenRF librtlsdr, _daq_core, Python 3.11 .venv)
./setup_macos.sh

# 2. Start Heimdall DAQ (wait ~8–12s for noise-source calibration lock)
cd Firmware
./daq_start_macos.sh

# 3. Stop cleanly
./daq_stop_macos.sh
```

- **TCP IQ Stream:** `127.0.0.1:5500` *(avoids macOS AirPlay Receiver on `:5000`; override via `HEIMDALL_IQ_PORT`)*
- **TCP Control (`FREQ`/`GAIN`):** `127.0.0.1:5001`
- **Full macOS guide, manual build steps, port details & troubleshooting:** see [**`MACOS_SETUP.md`**](MACOS_SETUP.md)

### Linux (`aarch64` / `x86_64` / Raspberry Pi 4 & 5)
For Raspberry Pi 4/5 or Orange Pi 5B, KrakenRF provides ready-to-use SD card images and install scripts. For bare-metal Linux installs:

```bash
cd Firmware
sudo env "PATH=$HOME/miniforge3/envs/kraken/bin:$PATH" ./daq_start_sm.sh

# Stop
sudo ./daq_stop.sh
```

- **TCP IQ Stream:** `0.0.0.0:5000` (when `out_data_iface_type = eth` in `Firmware/daq_chain_config.ini`)
- **TCP Control (`FREQ`/`GAIN`):** `0.0.0.0:5001`
- **Full Linux guide (prebuilt images, `udev`/blacklist, `Ne10`/`KFR`, Conda, MKL, unit tests):** see [**`LINUX_SETUP.md`**](LINUX_SETUP.md)

---

## Documentation & Configuration

| Resource | Description |
| :--- | :--- |
| [`MACOS_SETUP.md`](MACOS_SETUP.md) | Complete Apple Silicon macOS build, run, verification, and troubleshooting guide |
| [`MACOS_PORTING.md`](MACOS_PORTING.md) | Deep-dive architecture, IPC map, and engineering analysis of all macOS `arm64` porting fixes |
| [`LINUX_SETUP.md`](LINUX_SETUP.md) | Complete Linux (`aarch64`/`x86_64`) installation, Ne10/KFR, Conda, simulation, and testing guide |
| [`Firmware/daq_chain_config.ini`](Firmware/daq_chain_config.ini) | Sample rate, CPI size, gain, calibration, and output interface (`eth` vs `shmem`) configuration |
| [`Documentation/`](Documentation/) | Upstream HeIMDALL DAQ architecture PDF documentation |
| [KrakenRF Wiki](https://github.com/krakenrf/krakensdr_docs/wiki) | Official KrakenSDR hardware, DOA, and Passive Radar documentation |

---

## License & Attribution

This project is free software licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see [`LICENSE`](LICENSE). It comes with **no warranty** to the extent permitted by applicable law.

- **Original Upstream Project:** [`krakenrf/heimdall_daq_fw`](https://github.com/krakenrf/heimdall_daq_fw)
- **Original Authors:** Tamás Pető, Carl Laufer (KrakenRF)
- **macOS Apple Silicon Fork Modifications (2026):** Maintained in [`theonlysonnet/heimdall_daq_fw`](https://github.com/theonlysonnet/heimdall_daq_fw) under the same GPL-3.0 license.
