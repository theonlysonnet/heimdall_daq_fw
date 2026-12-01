# Linux Setup Guide — HeIMDALL DAQ Firmware

Detailed Linux installation, build, optimization, and testing instructions for **ARM64 (`aarch64`, e.g., Raspberry Pi 4/5, Orange Pi 5B)** and **`x86_64`** Linux systems.

Tested on Raspberry Pi 4 (2 GB, 4 GB, and 8 GB models), [RaspiOS Lite 64-bit](https://downloads.raspberrypi.org/raspios_lite_arm64/images), Ubuntu 64-bit, and Armbian 64-bit. A system with at least 4 CPU cores is recommended.

---

## 1. Prebuilt Images & Install Scripts

If you are running a Raspberry Pi 4/5 or Orange Pi 5B, KrakenRF recommends starting with their ready-to-use images:
- Dropbox: https://www.dropbox.com/scl/fo/uf6uosh31syxwt8m32pl4/ANeDj_epfa_PRliPPqCDSoU?rlkey=ovo459p6aiwio785d0h56lj7h&e=1&dl=0
- Google Drive: https://drive.google.com/drive/folders/14NuCOGM1Fh1QypDNMngXEepKYRBsG--B?usp=sharing

These images contain Heimdall and the Direction Finding software, which autostarts on boot when the KrakenSDR is plugged in and powered.

- Direction Finding Quickstart Guide: https://github.com/krakenrf/krakensdr_docs/wiki/02.-Direction-Finding-Quickstart-Guide
- VirtualBox, Docker Images, and Automated Install Scripts: https://github.com/krakenrf/krakensdr_docs/wiki/09.-VirtualBox,-Docker-Images-and-Install-Scripts#install-scripts

---

## 2. Manual Step-by-Step Installation (Linux `aarch64` / `x86_64`)

Manual installation is only required if you are not using a premade image or install script and are setting up from a clean 64-bit Linux system.

> Note: Conda/Miniforge requires a 64-bit system. Steps prefixed with `[ARM]` apply only to `aarch64` systems; steps prefixed with `[x86_64]` apply only to `x86_64` systems.

### Step 1: Install Build Dependencies
```bash
sudo apt update
sudo apt install build-essential git cmake libusb-1.0-0-dev lsof libzmq3-dev
```

If you are using a KerberosSDR on a Raspberry Pi 4 with third-party switches by Corey Koval (or equivalent):
```bash
sudo apt install pigpio
```

### Step 2: Install Custom KrakenRF `librtlsdr` Driver & `udev` Rules
```bash
cd
git clone https://github.com/krakenrf/librtlsdr
cd librtlsdr
sudo cp rtl-sdr.rules /etc/udev/rules.d/rtl-sdr.rules
mkdir build
cd build
cmake ../ -DINSTALL_UDEV_RULES=ON
make
sudo ln -s ~/librtlsdr/build/src/rtl_test /usr/local/bin/kraken_test

echo 'blacklist dvb_usb_rtl28xxu' | sudo tee --append /etc/modprobe.d/blacklist-dvb_usb_rtl28xxu.conf
```

Restart the system:
```bash
sudo reboot
```

### Step 3A: `[ARM]` Install the Ne10 DSP Library
For ARM 64-bit (e.g., 64-bit Raspberry Pi OS on Pi 4 — see [Ne10 build docs](https://github.com/projectNe10/Ne10/blob/master/doc/building.md#building-ne10)):
```bash
cd
git clone https://github.com/krakenrf/Ne10
cd Ne10
mkdir build
cd build
cmake -DNE10_LINUX_TARGET_ARCH=aarch64 -DGNULINUX_PLATFORM=ON -DCMAKE_C_FLAGS="-mcpu=native -Ofast -funsafe-math-optimizations" ..
make
```

### Step 3B: `[x86_64]` Install the KFR DSP Library
```bash
sudo apt-get install clang
```
Build and install KFR:
```bash
cd
git clone https://github.com/krakenrf/kfr
cd kfr
mkdir build
cd build
cmake -DENABLE_CAPI_BUILD=ON -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_BUILD_TYPE=Release ..
make
```
Copy built libraries and headers and refresh the linker cache:
```bash
sudo cp ~/kfr/build/lib/* /usr/local/lib
sudo mkdir -p /usr/include/kfr
sudo cp ~/kfr/include/kfr/capi.h /usr/include/kfr
sudo ldconfig
```

### Step 4: Install Miniforge
- **`[ARM]`:**
  ```bash
  cd
  wget https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-aarch64.sh
  chmod ug+x Miniforge3-Linux-aarch64.sh
  ./Miniforge3-Linux-aarch64.sh
  ```
- **`[x86_64]`:**
  ```bash
  cd
  wget https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh
  chmod ug+x Miniforge3-Linux-x86_64.sh
  ./Miniforge3-Linux-x86_64.sh
  ```

Log out and back in (or `sudo reboot`), then disable base auto-activation:
```bash
conda config --set auto_activate_base false
```
Log out and back in again.

### Step 5: Set Up the `kraken` Conda Environment
```bash
conda create -n kraken python=3.9.7
conda activate kraken

conda install scipy==1.9.3
conda install numba==0.56.4
conda install configparser
conda install pyzmq
conda install scikit-rf
```

#### Optional `[x86_64]` Intel MKL / SVML Optimizations
On Intel (and AMD) `x86_64` CPUs, installing MKL BLAS and `icc_rt` provides a speed boost:
```bash
conda activate kraken
conda install "blas=*=mkl"
conda install -c numba icc_rt
```

### Step 6: Clone & Build Heimdall C Core
```bash
cd
mkdir -p krakensdr && cd krakensdr
git clone https://github.com/theonlysonnet/heimdall_daq_fw
cd heimdall_daq_fw/Firmware/_daq_core
```

Copy KrakenRF `librtlsdr` static library and headers into `_daq_core/`:
```bash
cp ~/librtlsdr/build/src/librtlsdr.a .
cp ~/librtlsdr/include/rtl-sdr.h .
cp ~/librtlsdr/include/rtl-sdr_export.h .
```

- **`[ARM]` only:** Copy `libNE10.a`:
  ```bash
  cp ~/Ne10/build/modules/libNE10.a .
  ```
- **`[PI 4 ONLY]` (optional):** If using a KerberosSDR with Corey Koval third-party switches, uncomment `PIGPIO=-lpigpio -DUSEPIGPIO` in `Makefile`.

Build Heimdall:
```bash
make
```

---

## 3. Running, Simulation & Testing (Linux)

Configure parameters in `Firmware/daq_chain_config.ini` before starting (`out_data_iface_type = eth` exposes TCP `:5000` for IQ data and `:5001` for control; `shmem` uses local shared memory).

### Start / Stop Live DAQ
```bash
cd Firmware
sudo env "PATH=$HOME/miniforge3/envs/kraken/bin:$PATH" ./daq_start_sm.sh

# Stop
sudo ./daq_stop.sh
```

### Simulation Mode
```bash
cd Firmware
sudo ./daq_synthetic_start.sh
```

### Logs & Unit Tests
- Runtime logs are written to `Firmware/_logs/`.
- Run unit tests with `Firmware/unit_test.sh` (detailed results are written to `Firmware/_testing/test_logs/`; using the config in `config_files/unit_test_k4/` is recommended).
- Full PDF documentation is in `Documentation/`.
- For KrakenRF's official DOA web UI, see https://github.com/krakenrf/krakensdr_doa.

---

## Appendix: Building Python 3.8 from Source (Legacy Distros Only)

Python 3.8+ is required for `multiprocessing.shared_memory`. Modern Ubuntu/Raspberry Pi OS distributions already include Python 3.8+, so this is only needed on older systems:
```bash
sudo apt-get update
sudo apt-get install -y build-essential tk-dev libncurses5-dev libncursesw5-dev libreadline6-dev libdb5.3-dev libgdbm-dev libsqlite3-dev libssl-dev libbz2-dev libexpat1-dev liblzma-dev zlib1g-dev libffi-dev tar wget vim
wget https://www.python.org/ftp/python/3.8.0/Python-3.8.0.tgz
sudo tar zxf Python-3.8.0.tgz
cd Python-3.8.0
sudo ./configure --enable-optimizations
sudo make -j 4
sudo make install
```
