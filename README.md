# jetson-orin-slim

Minimal-overhead QSPI firmware carveout trimming and headless OS configuration
for **NVIDIA Jetson Orin Nano 8 GB Super** running **JetPack 7.2.2 / Jetson
Linux R39.2.2**.

Reclaims **+272.7 MiB of `MemTotal`** and **+347.4 MiB of free CUDA memory**
over stock JetPack 7.2.2, yielding **`7,754.5 MiB` `MemTotal`**,
**`7,420.5 MiB` `MemAvailable`**, and **`7,309.1 MiB` free CUDA memory**
(verified with a live `7,200 MiB` `cudaMalloc` + `cudaMemset` allocation).

## Qualified Scope

* **Hardware:** Jetson Orin Nano 8 GB DevKit Super (`p3768-0000` + `p3767-0005`,
  NVMe boot).
* **Software:** JetPack 7.2.2 / Jetson Linux R39.2.2 (`6.8.12-1029-tegra`,
  `nvgpu-l4t`, CUDA 13.2).
* **Not qualified on:** Orin NX, AGX Orin, SD-card-only rootfs without passing
  `--boot-order BootOrderSD.dtbo`, or older JetPack 6 / R36 releases.
* **No proprietary binaries redistributed:** This repository contains only BCT
  device-tree source overrides, OS configs, and scripts. `scripts/flash-qspi.sh`
  downloads the official `Jetson_Linux_R39.2.2_aarch64.tbz2` archive directly
  from NVIDIA at flash time.

## Measured Results (Orin Nano 8 GB Super)

All R39.2.2 measurements were taken after `echo 3 > /proc/sys/vm/drop_caches`
with `cma=44M`, `swiotlb=2048`, `vm.min_free_kbytes=16384`, and `nvmap` page
pools disabled.

| Configuration | `MemTotal` | `MemAvailable` | CUDA Free (`cudaMemGetInfo`) | Delta CUDA Free vs Stock R39.2.2 |
|---|---:|---:|---:|---:|
| R36.5 (previous stripped baseline) | `7,668.0 MiB` | `7,333.0 MiB` | — | — |
| R39.2.2 stock QSPI + stripped OS | `7,481.8 MiB` | `7,137.0 MiB` | `6,961.7 MiB` | — |
| + Tier 1 (RCE/cam, ETR, APE, PVA, ramoops, SCE) | `7,553.4 MiB` | `7,180.3 MiB` | `7,073.4 MiB` | `+111.7 MiB` |
| + Tier 3 (`OEM_SC7`, `MCE_COVERAGE`, `TEMP_FSI_LOAD`) | `7,619.4 MiB` | `7,237.5 MiB` | `7,149.6 MiB` | `+187.9 MiB` |
| + Tier 2 (Display/DCE: `DISP_EARLY_BOOT_FB`, `DCE`, `TSEC_DCE`) | `7,689.5 MiB` | `7,371.6 MiB` | `7,259.3 MiB` | `+297.6 MiB` |
| + `INTERWORLD_SHMEM` 64M → 32M + `uefi_t23x_simple_pcie.bin` | `7,722.5 MiB` | `7,371.5 MiB` | `7,260.4 MiB` | `+298.7 MiB` |
| **+ `CARVEOUT_UEFI` 64M → 32M (final)** | **`7,754.5 MiB`** | **`7,420.5 MiB`** | **`7,309.1 MiB`** | **`+347.4 MiB`** |

Live CUDA allocation test on the final configuration:

```text
CUDA MemGetInfo : free=7309.1 MiB total=7754.5 MiB
CUDA stress     : cudaMalloc+cudaMemset(7200 MiB) OK (free while allocated: 81.8 MiB)
```

## What Is Disabled (Tradeoffs)

This profile is strictly for **headless CUDA compute over SSH/network**:

* **No display output** (`CARVEOUT_DISP_EARLY_BOOT_FB`, `CARVEOUT_DCE`,
  `CARVEOUT_DCE_TSEC`, `CARVEOUT_TSEC_DCE` zeroed; MB2 `auxp_controls@3`
  disabled; `/dce@d800000` and `/display@13800000` disabled in DTB; `nvidia_drm`
  and `tegra_drm` blacklisted).
* **No CSI cameras / ISP / VI** (`CARVEOUT_CAMERA_TASKLIST` and `CARVEOUT_RCE`
  zeroed; MB2 `auxp_controls@2` disabled; `/rtcpu@bc00000`, VI, ISP, and NVCSI
  disabled in DTB).
* **No hardware audio DSP** (`CARVEOUT_APE` zeroed; MB2 `auxp_controls@4`
  disabled; `/bus@0/aconnect@2900000` disabled in DTB).
* **No suspend-to-RAM (SC7)** (`disable_sc7 = <1>`, `CARVEOUT_OEM_SC7` zeroed).
* **No PVA, NVDEC, ramoops pstore, CoreSight ETR trace, or MCE coverage.**
* **Single-device UEFI (`uefi_t23x_simple_pcie.bin`)** configured for NVMe boot
  (`BootOrderNvme.dtbo`), which also drops UEFI boot time from ~14s to ~6s.

**What still works:** `nvgpu` CUDA 13.2, NVMe, PCIe, Wi-Fi / Ethernet, USB
(`CARVEOUT_XUSB` kept), serial debug UART (`CARVEOUT_SPE` kept), OP-TEE
(`CARVEOUT_TZDRAM` kept), A/B QSPI slots, and `nvfancontrol` / `nvpmodel`.

## Quick Start

### 1. Strip the OS (on the Jetson)

```bash
git clone <this-repo-url> jetson-orin-slim
cd jetson-orin-slim
sudo ./scripts/strip-os.sh
```

`strip-os.sh` keeps your current networking stack intact by default. If you have
already switched from `NetworkManager` to `systemd-networkd` + `wpa_supplicant`
with a static `/etc/resolv.conf` and want to mask `NetworkManager`,
`systemd-resolved`, `systemd-logind`, and `systemd-timesyncd` too (~28 MiB
`AnonPages` at idle):

```bash
sudo ./scripts/strip-os.sh --mask-all
```

> With `systemd-logind` masked, plain `sudo reboot` will fail; use
> `sudo systemctl --force reboot` instead (or `sudo ./scripts/enter-recovery.sh`
> to reboot straight into USB Force Recovery Mode).

### 2. Put the Jetson into Force Recovery Mode

Connect the Jetson Orin Nano's USB-C port to an x86_64 Linux host, then either
use the physical `FC REC` jumper/reset sequence or run directly on the Jetson:

```bash
sudo ./scripts/enter-recovery.sh
```

Verify on the host that `0955:7523` appears:

```bash
lsusb | grep -i 0955:7523
```

### 3. Flash Trimmed QSPI Firmware (from the x86_64 host)

This flashes **QSPI only** (`--qspi-only --no-systemimg`) — your NVMe rootfs is
not touched.

On any Linux host with Docker (Arch, Fedora, Ubuntu, etc.):

```bash
./scripts/flash-qspi.sh --docker
```

Or natively on an Ubuntu 24.04 x86_64 host (with `device-tree-compiler`,
`libxml2-utils`, `python3-yaml`, `lbzip2`, `cpio`, `lz4`, `zstd`, `usbutils`
installed):

```bash
sudo ./scripts/flash-qspi.sh
```

Useful flags:

* `--sparse`: passes `--sparseupdate` to `flash.sh` (~68s re-flash when
  iterating on BCT changes).
* `--boot-order BootOrderSD.dtbo`: boot from microSD instead of NVMe.
* `--keep-general-uefi`: keep stock `uefi_t23x_general.bin` and 64 MiB
  `CARVEOUT_UEFI` instead of `uefi_t23x_simple_pcie.bin` (costs ~33 MiB).
* `--no-flash`: offline dry-run build check without a connected Jetson.

### 4. Verify Memory and CUDA Allocation (on the Jetson)

```bash
sudo python3 ./scripts/verify-memory.py --drop-caches --alloc-mib 7200
```

## Reverting to Stock QSPI

If you ever need HDMI/DisplayPort, CSI cameras, audio, or suspend back, put the
Jetson into Force Recovery Mode and run:

```bash
./scripts/flash-qspi.sh --docker --restore-stock
```

And remove `/etc/modprobe.d/99-headless-no-display.conf` and restore your
`/boot/extlinux/extlinux.conf.bak.*` on the Jetson.

## Remaining Non-Available Memory Breakdown (`437.5 MiB`)

On the final `7,754.5 MiB` `MemTotal` boot, every remaining byte below
`8,192.0 MiB` is accounted for:

| Bucket | Size | Details |
|---|---:|---|
| Unmapped MB1/MB2 hardware gaps | `119.8 MiB` | `CARVEOUT_TZDRAM` (64M OP-TEE), `53.0 MiB` core firmware (`WPR2` 8M for `nvgpu` Falcon ACR, `PSC_TZ` 4M, MB1 internal BPMP/PSC/MCE/MTS/GR + alignment), `2.8 MiB` (`XUSB` 1M, `SPE` 1M, IPC) |
| Bootloader / UEFI `NOMAP` | `130.8 MiB` | `CARVEOUT_CCPLEX_INTERWORLD_SHMEM` (32M — MB2 halts at 0 or 4M), `CARVEOUT_UEFI` (32M) + `CARVEOUT_PROFILING` (2M), `63.7 MiB` UEFI runtime/SMBIOS/TPM pools, `1.1 MiB` misc |
| Linux kernel fixed overhead | `186.9 MiB` | `126.0 MiB` `vmemmap` (`struct page` array for 4 KiB pages across 8 GiB RAM) + `~60.9 MiB` kernel image, `swiotlb` (4M), and early memblock reservations |

## Repository Layout

* `bct/r39.2.2/p3767-0000/tegra234-mb1-bct-misc-p3767-0000.dts` — Trimmed MB1
  carveout configuration.
* `bct/r39.2.2/p3767-0000/tegra234-mb2-bct-misc-p3767-0000.dts` — MB2
  coprocessor disable overrides (`RCE`, `DCE`, `APE`, `PVA`).
* `os/` — Headless `modprobe.d`, `sysctl.d`, `journald.conf.d`, and
  `nvmap-no-pool.service` files.
* `scripts/flash-qspi.sh` — QSPI-only BSP downloader, patcher, and flasher.
* `scripts/enter-recovery.sh` — Software reboot into USB Force Recovery Mode.
* `scripts/strip-os.sh` — On-Jetson OS stripping and `extlinux.conf` tuner.
* `scripts/verify-memory.py` — Unified memory, memblock, and CUDA allocation
  verifier.
