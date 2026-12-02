#!/usr/bin/env bash
# Build the stripped 20 MB headless Linux 6.8.12-1029-slim-tegra kernel and
# NVIDIA OOT / nvgpu / Wi-Fi / Ethernet modules for Jetson Orin Nano (R39.2.2).
#
# Reclaims ~23.8 MiB of static kernel RAM (MemTotal) plus lower slab/vmalloc
# overhead compared to the 52 MB stock R39.2.2 kernel Image.
#
# Output tarball uses usr/lib/modules/... (NOT top-level lib/) so extracting
# onto / preserves Ubuntu 24.04's /lib -> usr/lib usrmerge symlink!

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SOURCES_URL="https://developer.nvidia.com/downloads/embedded/L4T/r39_Release_v2.2/sources/public_sources.tbz2"
DEFCONFIG="${REPO_ROOT}/kernel/r39.2.2/tegra234_headless_slim_defconfig"

WORK_DIR="${REPO_ROOT}/work"
OUT_TARBALL=""
DOCKER_IMAGE="ubuntu:24.04"
USE_DOCKER=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --docker                Run build inside an Ubuntu 24.04 Docker container.
  --docker-image IMAGE    Container image for --docker (default: ${DOCKER_IMAGE}).
  --work-dir DIR          Build/cache directory (default: ${WORK_DIR}).
  --out PATH              Output tarball path (default: <work-dir>/slim-kernel-bundle.tar.gz).
  -h, --help              Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --docker) USE_DOCKER=1; shift ;;
        --docker-image) DOCKER_IMAGE="$2"; shift 2 ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --out) OUT_TARBALL="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

mkdir -p "${WORK_DIR}"
WORK_DIR="$(cd "${WORK_DIR}" && pwd)"
[[ -z "${OUT_TARBALL}" ]] && OUT_TARBALL="${WORK_DIR}/slim-kernel-bundle.tar.gz"

if [[ "${USE_DOCKER}" -eq 1 ]]; then
    exec docker run --rm --network host \
        -v "${REPO_ROOT}:/repo:ro" \
        -v "${WORK_DIR}:/work" \
        "${DOCKER_IMAGE}" \
        bash -c '
            set -euo pipefail
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq \
                build-essential bc bison flex libssl-dev libelf-dev dwarves \
                gcc-aarch64-linux-gnu g++-aarch64-linux-gnu device-tree-compiler \
                curl lbzip2 bzip2 kmod cpio python3 >/dev/null
            exec /repo/scripts/build-slim-kernel.sh --work-dir /work --out /work/slim-kernel-bundle.tar.gz
        '
fi

cd "${WORK_DIR}"
if [[ ! -f public_sources.tbz2 ]]; then
    echo "Downloading R39.2.2 public_sources.tbz2 from NVIDIA..."
    curl -fL --retry 3 -o public_sources.tbz2.part "${SOURCES_URL}"
    mv public_sources.tbz2.part public_sources.tbz2
fi

mkdir -p sources kernel_build
if [[ ! -f sources/Linux_for_Tegra/source/kernel_src.tbz2 ]]; then
    tar -I lbzip2 -xf public_sources.tbz2 -C sources \
        Linux_for_Tegra/source/kernel_src.tbz2 \
        Linux_for_Tegra/source/kernel_oot_modules_src.tbz2 \
        Linux_for_Tegra/source/kernel_nvgpu_src.tbz2
fi

cd "${WORK_DIR}/kernel_build"
[[ -d kernel/kernel-noble ]] || tar -I lbzip2 -xf "${WORK_DIR}/sources/Linux_for_Tegra/source/kernel_src.tbz2"
[[ -d nvidia-oot ]] || tar -I lbzip2 -xf "${WORK_DIR}/sources/Linux_for_Tegra/source/kernel_oot_modules_src.tbz2"
[[ -d nvgpu ]] || tar -I lbzip2 -xf "${WORK_DIR}/sources/Linux_for_Tegra/source/kernel_nvgpu_src.tbz2"

KSRC="${WORK_DIR}/kernel_build/kernel/kernel-noble"
KOUT="${WORK_DIR}/kernel_build/out_slim"
STAGE="${WORK_DIR}/kernel_build/stage_slim"
mkdir -p "${KOUT}"
rm -rf "${STAGE}" && mkdir -p "${STAGE}/boot" "${STAGE}/usr"

cp "${DEFCONFIG}" "${KSRC}/arch/arm64/configs/tegra234_headless_slim_defconfig"
make -C "${KSRC}" O="${KOUT}" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- tegra234_headless_slim_defconfig

echo "Building stripped Linux 6.8.12-1029-slim-tegra Image and in-tree modules..."
make -C "${KSRC}" O="${KOUT}" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"$(nproc)" Image modules

echo "Installing in-tree modules..."
make -C "${KSRC}" O="${KOUT}" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
    INSTALL_MOD_PATH="${STAGE}/usr" INSTALL_MOD_STRIP=1 modules_install

echo "Building NVIDIA OOT and nvgpu modules (kernel_name=noble, headless)..."
export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-
export KERNEL_HEADERS="${KOUT}"
export KERNEL_OUTPUT="${KOUT}"
export INSTALL_MOD_PATH="${STAGE}/usr"
make -C "${WORK_DIR}/kernel_build" \
    kernel_name=noble \
    NVIDIA_DISPLAY_MODULE_TARGETS="" \
    KERNEL_HEADERS="${KOUT}" \
    KERNEL_OUTPUT="${KOUT}" \
    INSTALL_MOD_PATH="${STAGE}/usr" \
    -j"$(nproc)" modules
make -C "${WORK_DIR}/kernel_build" \
    kernel_name=noble \
    NVIDIA_DISPLAY_MODULE_TARGETS="" \
    KERNEL_HEADERS="${KOUT}" \
    KERNEL_OUTPUT="${KOUT}" \
    INSTALL_MOD_PATH="${STAGE}/usr" \
    INSTALL_MOD_STRIP=1 modules_install

cp "${KOUT}/arch/arm64/boot/Image" "${STAGE}/boot/Image-slim"
# Remove build/source symlinks pointing into the build container
find "${STAGE}/usr/lib/modules" -maxdepth 2 \( -name build -o -name source \) -delete

echo "Packaging ${OUT_TARBALL} (usr/lib/modules layout for Ubuntu 24.04 usrmerge safety)..."
tar -C "${STAGE}" -czf "${OUT_TARBALL}" boot/Image-slim usr/lib/modules
ls -lh "${STAGE}/boot/Image-slim" "${OUT_TARBALL}"

cat <<EOF

Done! To install on the Jetson Orin Nano:
  1. Copy ${OUT_TARBALL} to the Jetson and extract safely:
       sudo tar --keep-directory-symlink -C / -xzf slim-kernel-bundle.tar.gz
       sudo depmod -a 6.8.12-1029-slim-tegra
  2. Add a LABEL slim entry pointing to /boot/Image-slim (with INITRD /boot/initrd)
     above LABEL primary in /boot/extlinux/extlinux.conf and set DEFAULT slim.
EOF
