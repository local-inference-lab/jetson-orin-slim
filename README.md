# jetson-orin-slim

Minimal-overhead QSPI firmware carveout trimming, headless OS configuration,
custom 16 MiB OP-TEE, stripped Linux 6.8 kernel, and 896 KiB headless UEFI for
**NVIDIA Jetson Orin Nano 8 GB Super** running **JetPack 7.2.2 / Jetson Linux
R39.2.2**.

Reclaims **+458.8 MiB of `MemTotal`** and **+660–686 MiB of free CUDA memory**
over an already-stripped stock JetPack 7.2.2 installation, yielding:

* **`7,940.6 MiB` `MemTotal`** (`96.93%` of the 8,192 MiB physical DRAM on the board)
* **`7,721.9 MiB` `MemAvailable`** (`Unevictable: 0 kB` after `switch_root` initrd fix)
* **`7,621.7 MiB` free CUDA Driver API memory** (`cuMemGetInfo_v2` at `0 MiB` swap; up to `7,647.5 MiB` after idle swap-out)
* **`7,640 MiB` live `cuMemAlloc_v2` + `cuMemsetD8_v2` + `cuCtxSynchronize`** verified
  (plus 512×512 cuBLAS SGEMM verified)
* **~11-second cold boot to SSH**, `MAXN_SUPER` power mode, zero failed systemd units

## Qualified Scope

* **Hardware:** Jetson Orin Nano 8 GB DevKit Super (`p3768-0000` + `p3767-0005`,
  NVMe boot).
* **Software:** JetPack 7.2.2 / Jetson Linux R39.2.2 (`6.8.12-1029-tegra` /
  custom `6.8.12-1029-slim-tegra`, `nvgpu-l4t`, CUDA 13.4).
* **Not qualified on:** Orin NX, AGX Orin, SD-card-only rootfs without passing
  `--boot-order BootOrderSD.dtbo`, or older JetPack 6 / R36 releases.
* **No proprietary binaries redistributed:** This repository contains only BCT
  device-tree source overrides, kernel/UEFI defconfigs, OS configs, and build /
  flash scripts. The scripts download official R39.2.2 BSP/sources from NVIDIA
  and clone `NVIDIA/edk2-nvidia` (`uefi-202608.2`) at build/flash time.

## Measured Progression (Orin Nano 8 GB Super)

All R39.2.2 measurements were taken on hardware after
`echo 3 > /proc/sys/vm/drop_caches` with `nvmap` page pools disabled.

| Stage | `MemTotal` | `MemAvailable` | CUDA Free (`cudaMemGetInfo`) | Live `cudaMalloc` + `cudaMemset` | Delta CUDA Free vs Stock R39.2.2 |
|---|---:|---:|---:|---|---:|
| R36.5 (previous stripped baseline) | `7,668.0 MiB` | `7,333.0 MiB` | — | — | — |
| Stock R39.2.2 QSPI + stripped OS (`cma=44M`, `swiotlb=2048`) | `7,481.8 MiB` | `7,137.0 MiB` | `6,961.7 MiB` | — | — |
| + Tier 1 BCT (RCE/cam, ETR, APE, PVA, ramoops, SCE) | `7,553.4 MiB` | `7,180.3 MiB` | `7,073.4 MiB` | — | `+111.7 MiB` |
| + Tier 3 BCT (`OEM_SC7`, `MCE_COVERAGE`, `TEMP_FSI_LOAD`) | `7,619.4 MiB` | `7,237.5 MiB` | `7,149.6 MiB` | — | `+187.9 MiB` |
| + Tier 2 BCT (Display/DCE: `DISP_EARLY_BOOT_FB`, `DCE`, `TSEC_DCE`) | `7,689.5 MiB` | `7,371.6 MiB` | `7,259.3 MiB` | `7,100 MiB` OK | `+297.6 MiB` |
| + `INTERWORLD_SHMEM` 64M → 32M + `uefi_t23x_simple_pcie.bin` | `7,722.5 MiB` | `7,371.5 MiB` | `7,260.4 MiB` | — | `+298.7 MiB` |
| + `CARVEOUT_UEFI` 64M → 32M | `7,754.5 MiB` | `7,420.5 MiB` | `7,309.1 MiB` | `7,200 MiB` OK | `+347.4 MiB` |
| + VM sysctls (`min_free=8192`, `lowmem_reserve=2048`) + `cma=16M` | `7,754.5 MiB` | `7,466.4 MiB` | `7,358.4 MiB` | `7,250 MiB` OK | `+396.7 MiB` |
| + `INTERWORLD_SHMEM` 32M → 8M, `CARVEOUT_UEFI` 32M → 24M, `swiotlb=512` | `7,788.6 MiB` | `7,450.2 MiB` | `7,352.4 MiB` | `7,350 MiB` OK | `+390.7 MiB` |
| + Custom 16 MiB TZDRAM OP-TEE (`+48 MiB`) | `7,836.6 MiB` | `7,486.3 MiB` | `7,393.7 MiB` | — | `+432.0 MiB` |
| + Stripped 20 MB Linux 6.8 kernel + `nvgpu` CBC trim (`comptag_mem_deduct`) | `7,860.4 MiB` | `7,629.0 MiB` | `7,519.4 MiB` | `7,480 MiB` OK | `+557.7 MiB` |
| + Custom 896 KiB headless UEFI (`PcdUefiCarveoutOsReclaimable=TRUE`, RuntimeServices `64+64`) | `7,908.2 MiB` | `7,673.8 MiB` | `7,570.0 MiB` | `7,540 MiB` OK (`cudart`) | `+608.3 MiB` |
| + Headless UEFI FPDT pad zeroed (`PcdExtFpdtBootRecordPadSize=0`) | `7,940.6 MiB` | `7,697.3 MiB` | `7,592.4 MiB` (`cudart`) / `7,608.4 MiB` (`libcuda`) | `7,600 MiB` OK (`libcuda`) | `+646.7 MiB` |
| **+ `switch_root` initrd (frees 29.4 MiB leaked `ramfs`, `Unevictable=0`, final)** | **`7,940.6 MiB`** | **`7,721.9 MiB`** | **`7,621.7 MiB`** (`0 MiB` swap) / **`7,647.5 MiB`** | **`7,640 MiB` OK (`libcuda`)** | **`+660.0 MiB`** |

Final verification output (`scripts/verify-memory.py --drop-caches --alloc-mib 7640`, using the CUDA Driver API `libcuda.so.1` directly without `libcudart.so` overhead):

```text
Unevictable:     0 kB (down from 30,676 kB with stock chroot initrd)
MemTotal:        8131188 kB (7940.6 MiB)
MemAvailable:    7907248 kB (7721.9 MiB)
CUDA Driver API: free=7621.7 MiB total=7940.6 MiB (0 MiB swap)
CUDA stress:     cuMemAlloc_v2+cuMemsetD8_v2(7640 MiB) OK (138.9 ms, 33.0 MiB rem)
cuBLAS 512x512 SGEMM: ok=True
```

## What Is Disabled (Tradeoffs)

This profile is strictly for **headless CUDA compute over SSH/network**:

* **No display output** (`CARVEOUT_DISP_EARLY_BOOT_FB`, `CARVEOUT_DCE`,
  `CARVEOUT_DCE_TSEC`, `CARVEOUT_TSEC_DCE` zeroed; MB2 `auxp_controls@3`
  disabled; `/dce@d800000` and `/display@13800000` disabled in DTB; `nvidia_drm`
  and `tegra_dce` blacklisted).
  * Note: `tegra_drm` (`~0.32 MiB`) is intentionally **kept enabled** because
    JetPack 7.2.2 `libcuda.so` requires `/dev/dri/renderD128` or CUDA
    initialization fails with `cudaErrorNotSupported` (`rc=801`).
* **No GPU ROP framebuffer compression tags (`comptag_mem_deduct`)** — shrinks
  `nvgpu`'s `compbit_backing_store` from `30.8 MiB` to `~64 KiB` before
  `nvpmodel.service` powers on `17000000.gpu` (`+30.5 MiB` RAM; CUDA compute
  and cuBLAS are unaffected).
* **No CSI cameras / ISP / VI** (`CARVEOUT_CAMERA_TASKLIST` and `CARVEOUT_RCE`
  zeroed; MB2 `auxp_controls@2` disabled; `/rtcpu@bc00000`, VI, ISP, and NVCSI
  disabled in DTB).
* **No hardware audio DSP** (`CARVEOUT_APE` zeroed; MB2 `auxp_controls@4`
  disabled; `/bus@0/aconnect@2900000` disabled in DTB).
* **No suspend-to-RAM (SC7)** (`disable_sc7 = <1>`, `CARVEOUT_OEM_SC7` zeroed).
* **No PVA, NVDEC, ramoops pstore, CoreSight ETR trace, or MCE coverage.**
* **Optional custom headless UEFI (`build-headless-uefi.sh`):** disables
  UEFI display/logo, fTPM, StMM/capsule updates, Secure Boot, UEFI USB, and
  FPDT boot timing logs, and uses emulated UEFI variables
  (`CONFIG_VARIABLE_EMULATED=y`). Boot time drops to ~11s, and `CARVEOUT_UEFI`
  (`24 MiB`), FPDT (`32 MiB`), and RuntimeServices pre-reservation (`~30 MiB`)
  are reclaimed by Linux.

**What still works:** `nvgpu` CUDA 13.4 + cuBLAS, NVMe, PCIe, Wi-Fi (`rtl8822ce`)
/ Ethernet (`r8168`), Linux USB (`CARVEOUT_XUSB` kept), serial debug UART
(`CARVEOUT_SPE` kept), OP-TEE (`CARVEOUT_TZDRAM` kept at 16 MiB or 64 MiB),
A/B QSPI slots, `nvfancontrol`, and `nvpmodel` (`MAXN_SUPER`).

## Quick Start

You can stop after **Level 1** (fast, no source builds, `~7,788.6 MiB` `MemTotal` /
`~7,380+ MiB` CUDA free with CBC trim) or run **Level 2** (full source builds for
OP-TEE + slim kernel + headless UEFI to reach **`7,940.6 MiB` `MemTotal` /
`7,592.4 MiB` CUDA free**).

### Level 1: OS Strip + BCT-Trimmed QSPI (No Source Builds)

1. **Strip the OS (on the Jetson):**

   ```bash
   git clone <this-repo-url> jetson-orin-slim
   cd jetson-orin-slim
   sudo ./scripts/strip-os.sh
   ```

   `strip-os.sh` installs the headless `modprobe.d` blacklist (keeping
   `tegra_drm`), `vm.min_free_kbytes = 8192` + `vm.lowmem_reserve_ratio`,
   `nvgpu` CBC trim (`comptag_mem_deduct`), `nvmap-no-pool.service`,
   `cma=16M swiotlb=512`, and masks desktop/audio/camera/BT services while
   preserving your networking stack.

   If you have already switched from `NetworkManager` to `systemd-networkd` +
   `wpa_supplicant` with a static `/etc/resolv.conf`, pass `--mask-all` to also
   mask `NetworkManager`, `systemd-resolved`, `systemd-logind`, and
   `systemd-timesyncd` (with `systemd-logind` masked, use
   `sudo systemctl --force reboot`).

2. **Put the Jetson into Force Recovery Mode:**

   Connect the Jetson's USB-C port to an x86_64 Linux host, then run on the
   Jetson (or use the physical `FC REC` jumper):

   ```bash
   sudo ./scripts/enter-recovery.sh
   ```

   Verify `0955:7523` on the host (`lsusb | grep -i 0955:7523`).

3. **Flash Trimmed QSPI Firmware (from the x86_64 host):**

   Flashes **QSPI only** (`--qspi-only --no-systemimg`); NVMe rootfs is untouched.

   ```bash
   ./scripts/flash-qspi.sh --docker
   ```

### Level 2: Full Stack (+152 MiB More → `7,940.6 MiB` `MemTotal` / `7,592.4 MiB` CUDA Free)

Build all three optional source components on your x86_64 host (inside Ubuntu
24.04 Docker via `--docker`):

1. **Build 16 MiB TZDRAM OP-TEE (`+48 MiB`):**

   ```bash
   ./scripts/build-optee-16m.sh --docker
   # Outputs: work/tos-optee_t234_16m.img
   ```

2. **Build 896 KiB Headless UEFI (`+80 MiB`):**

   ```bash
   ./scripts/build-headless-uefi.sh --docker
   # Outputs: work/uefi_t23x_headless_pcie.bin
   ```

3. **Flash QSPI with both custom binaries:**

   ```bash
   ./scripts/flash-qspi.sh --docker \
       --tos-image work/tos-optee_t234_16m.img \
       --uefi-image work/uefi_t23x_headless_pcie.bin
   ```

   Because the headless UEFI uses emulated variables (`CONFIG_VARIABLE_EMULATED=y`),
   also pass `--emulated-uefi-vars` to `strip-os.sh` on the Jetson to mask
   `nv-l4t-bootloader-config.service`.

4. **Build and install the 20 MB stripped Linux 6.8 kernel (`+24 MiB` `MemTotal`):**

   ```bash
   ./scripts/build-slim-kernel.sh --docker
   # Outputs: work/slim-kernel-bundle.tar.gz
   ```

   Copy `work/slim-kernel-bundle.tar.gz` to the Jetson and install safely
   (preserving Ubuntu 24.04's `/lib -> usr/lib` usrmerge symlink):

   ```bash
   sudo tar --keep-directory-symlink -C / -xzf slim-kernel-bundle.tar.gz
   sudo depmod -a 6.8.12-1029-slim-tegra
   ```

   Add a `LABEL slim` entry above `LABEL primary` in
   `/boot/extlinux/extlinux.conf` pointing to `LINUX /boot/Image-slim` (keeping
   `INITRD /boot/initrd` and your existing `APPEND` line with `cma=16M swiotlb=512`),
   set `DEFAULT slim`, and reboot.

### Verify Memory and CUDA Allocation (on the Jetson)

```bash
sudo python3 ./scripts/verify-memory.py --drop-caches --alloc-mib 7640
```

## Reverting to Stock QSPI

To restore HDMI/DisplayPort, CSI cameras, audio, suspend, stock OP-TEE, and
stock General UEFI, put the Jetson into Force Recovery Mode and run:

```bash
./scripts/flash-qspi.sh --docker --restore-stock
```

On the Jetson, remove `/etc/modprobe.d/99-headless-no-display.conf`,
`/etc/udev/rules.d/99-nvgpu-comptag.rules`, and
`/etc/systemd/system/nvpmodel.service.d/10-trim-cbc.conf`, and restore
`/boot/extlinux/extlinux.conf.bak.*`.

## Remaining Non-Available Memory Breakdown (`251.4 MiB`)

On the final `7,940.6 MiB` `MemTotal` boot, every remaining MiB below
`8,192.0 MiB` physical DRAM is accounted for:

| Bucket | Size | Details |
|---|---:|---|
| Linux `struct page` `vmemmap` | `128.0 MiB` | Fixed `64 B` per `4 KiB` page across 8 GiB DRAM |
| Core Tegra234 MB1/MB2 hardware gaps | `~53.0 MiB` | `WPR2` (8M `nvgpu` Falcon ACR), `PSC_TZ` (4M), MB1 internal BPMP/PSC/MCE/MTS/GR, `XUSB` (1M), `SPE` (1M), IPC, alignment |
| Stripped Linux 6.8 kernel static image | `17.0 MiB` | `11.1 MiB` code + `4.0 MiB` rodata + `1.3 MiB` rwdata + `0.5 MiB` bss (down from `40.5 MiB` stock) |
| Custom OP-TEE TZDRAM | `16.0 MiB` | `CARVEOUT_TZDRAM` (`0xbe000000`, down from `64 MiB` stock; `8 MiB` fails to boot UEFI/Linux) |
| Bootloader / UEFI `NOMAP` | `18.75 MiB` | `CARVEOUT_CCPLEX_INTERWORLD_SHMEM` (`8.0 MiB`), `CARVEOUT_PROFILING` (`2.0 MiB`), misc (`1.0 MiB`), remaining UEFI runtime drivers (`7.75 MiB` — down from `~95 MiB` stock) |
| Remaining early kernel/firmware reserves | `~18.6 MiB` | `swiotlb` (`1.0 MiB`), DTB, early page tables, and alignment |

## Repository Layout

* `bct/r39.2.2/p3767-0000/tegra234-mb1-bct-misc-p3767-0000.dts` — Trimmed MB1
  carveout configuration (`INTERWORLD_SHMEM=8M`, `UEFI=24M`).
* `bct/r39.2.2/p3767-0000/tegra234-mb2-bct-misc-p3767-0000.dts` — MB2
  coprocessor disable overrides (`RCE`, `DCE`, `APE`, `PVA`).
* `kernel/r39.2.2/tegra234_headless_slim_defconfig` — Minimal `savedefconfig`
  for the 20 MB `6.8.12-1029-slim-tegra` kernel.
* `uefi/uefi-202608.2/t23x_headless_pcie.defconfig` — Minimal headless PCIe/NVMe
  `edk2-nvidia` defconfig for the 896 KiB UEFI binary.
* `os/` — Headless `modprobe.d`, `sysctl.d`, `journald.conf.d`, `udev`,
  `nvgpu-trim-cbc.sh`, and systemd service files.
* `scripts/flash-qspi.sh` — QSPI-only BSP downloader, patcher, and flasher
  (supports `--uefi-image`, `--tos-image`, `--sparse`, `--restore-stock`).
* `scripts/build-optee-16m.sh` — Reproducible 16 MiB TZDRAM OP-TEE builder.
* `scripts/build-slim-kernel.sh` — Reproducible 20 MB slim kernel + OOT/`nvgpu`
  builder (usrmerge-safe `usr/lib/modules` tarball).
* `scripts/build-headless-uefi.sh` — Reproducible 896 KiB headless UEFI builder.
* `scripts/enter-recovery.sh` — Software reboot into USB Force Recovery Mode.
* `scripts/strip-os.sh` — On-Jetson OS stripping and `extlinux.conf` tuner.
* `scripts/verify-memory.py` — Unified memory, memblock, and CUDA allocation
  verifier.
