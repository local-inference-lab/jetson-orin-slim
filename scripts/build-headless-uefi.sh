#!/usr/bin/env bash
# Build an 896 KiB stripped headless PCIe/NVMe edk2-nvidia UEFI image
# (uefi-202608.2) for Jetson Orin Nano (Tegra234 / R39.2.2).
#
# Reclaims ~80 MiB of NOMAP / firmware RAM over uefi_t23x_simple_pcie.bin:
#   - PcdUefiCarveoutOsReclaimable = TRUE      (reclaims all 24 MiB CARVEOUT_UEFI)
#   - PcdExtFpdtBootRecordPadSize  = 0x0       (removes 32 MiB FPDT log buffer)
#   - PcdPerformanceLibraryPropertyMask = 0
#   - PcdMemoryTypeEfiRuntimeServicesData = 64 (down from 4000 pages = 15.6 MiB)
#   - PcdMemoryTypeEfiRuntimeServicesCode = 64 (down from 4000 pages = 15.6 MiB)
#   - Display, Logo, fTPM, StMM, Secure Boot, Capsule/FMP, and UEFI USB disabled.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

UEFI_TAG="uefi-202608.2"
DEFCONFIG="${REPO_ROOT}/uefi/uefi-202608.2/t23x_headless_pcie.defconfig"

WORK_DIR="${REPO_ROOT}/work"
OUT_FILE=""
DOCKER_IMAGE="ubuntu:24.04"
USE_DOCKER=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --docker                Run build inside an Ubuntu 24.04 Docker container.
  --docker-image IMAGE    Container image for --docker (default: ${DOCKER_IMAGE}).
  --work-dir DIR          Build/cache directory (default: ${WORK_DIR}).
  --out PATH              Output UEFI binary path (default: <work-dir>/uefi_t23x_headless_pcie.bin).
  -h, --help              Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --docker) USE_DOCKER=1; shift ;;
        --docker-image) DOCKER_IMAGE="$2"; shift 2 ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --out) OUT_FILE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

mkdir -p "${WORK_DIR}"
WORK_DIR="$(cd "${WORK_DIR}" && pwd)"
[[ -z "${OUT_FILE}" ]] && OUT_FILE="${WORK_DIR}/uefi_t23x_headless_pcie.bin"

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
                build-essential git uuid-dev python3 python3-venv python3-virtualenv \
                acpica-tools nasm device-tree-compiler \
                gcc-12 g++-12 gcc-12-aarch64-linux-gnu g++-12-aarch64-linux-gnu >/dev/null
            exec /repo/scripts/build-headless-uefi.sh --work-dir /work --out /work/uefi_t23x_headless_pcie.bin
        '
fi

WS="${WORK_DIR}/uefi_ws"
mkdir -p "${WS}"
cd "${WS}"

if [[ ! -d edk2 ]]; then
    echo "Cloning NVIDIA edk2 (${UEFI_TAG})..."
    git clone --depth 1 --branch "${UEFI_TAG}" https://github.com/NVIDIA/edk2.git edk2
    # Only top-level submodules (avoid huge openssl test submodules)
    git -C edk2 submodule update --init --depth 1
fi

for pair in \
    "edk2-non-osi https://github.com/NVIDIA/edk2-non-osi.git" \
    "edk2-platforms https://github.com/NVIDIA/edk2-platforms.git" \
    "edk2-infineon https://github.com/NVIDIA/edk2-infineon.git" \
    "edk2-redfish-client https://github.com/NVIDIA/edk2-redfish-client.git" \
    "edk2-nvidia https://github.com/NVIDIA/edk2-nvidia.git" \
    "edk2-nvidia-non-osi https://github.com/NVIDIA/edk2-nvidia-non-osi.git"
do
    set -- $pair
    dir="$1" url="$2"
    if [[ ! -d "${dir}" ]]; then
        echo "Cloning ${dir} (${UEFI_TAG})..."
        git clone --depth 1 --branch "${UEFI_TAG}" "${url}" "${dir}"
    fi
done

# Use gcc-12 / aarch64-linux-gnu-gcc-12 via wrapper dir if installed
if command -v gcc-12 >/dev/null 2>&1 && command -v aarch64-linux-gnu-gcc-12 >/dev/null 2>&1; then
    mkdir -p "${WORK_DIR}/uefi_bin"
    for t in gcc g++ cpp gcc-ar gcc-nm gcc-ranlib; do
        ln -sf "/usr/bin/${t}-12" "${WORK_DIR}/uefi_bin/${t}"
        ln -sf "/usr/bin/aarch64-linux-gnu-${t}-12" "${WORK_DIR}/uefi_bin/aarch64-linux-gnu-${t}"
    done
    export PATH="${WORK_DIR}/uefi_bin:${PATH}"
    export CROSS_COMPILER_PREFIX="${WORK_DIR}/uefi_bin/aarch64-linux-gnu-"
fi

cp "${DEFCONFIG}" edk2-nvidia/Platform/NVIDIA/Tegra/DefConfigs/t23x_headless_pcie.defconfig

DSC="edk2-nvidia/Platform/NVIDIA/NVIDIA.common.dsc.inc"
[[ -f "${DSC}.orig" ]] || cp "${DSC}" "${DSC}.orig"
cp "${DSC}.orig" "${DSC}"

python3 - "${DSC}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
for old, new in [
    ("PcdMemoryTypeEfiRuntimeServicesData|4000", "PcdMemoryTypeEfiRuntimeServicesData|64"),
    ("PcdMemoryTypeEfiRuntimeServicesCode|4000", "PcdMemoryTypeEfiRuntimeServicesCode|64"),
    ("PcdPerformanceLibraryPropertyMask|1", "PcdPerformanceLibraryPropertyMask|0"),
    ("PcdExtFpdtBootRecordPadSize|0x2000000", "PcdExtFpdtBootRecordPadSize|0x0"),
]:
    assert old in s, f"Expected PCD line not found in {p}: {old}"
    s = s.replace(old, new)

target = "!ifdef CONFIG_BUILD_ANDROID\r\n  gNVIDIATokenSpaceGuid.PcdBootAndroidImage|TRUE\r\n  gNVIDIATokenSpaceGuid.PcdUefiCarveoutOsReclaimable|TRUE\r\n!endif"
if target not in s:
    target = target.replace("\r\n", "\n")
assert target in s, "PcdUefiCarveoutOsReclaimable anchor not found"
s = s.replace(target, target + "\n  gNVIDIATokenSpaceGuid.PcdUefiCarveoutOsReclaimable|TRUE\n", 1)
p.write_text(s)
PY

export UEFI_SKIP_UPDATE=1
edk2-nvidia/Platform/NVIDIA/Tegra/build.sh \
    --init-defconfig edk2-nvidia/Platform/NVIDIA/Tegra/DefConfigs/t23x_headless_pcie.defconfig \
    TARGET=RELEASE

BUILT="$(ls -1 images/uefi_t23x_headless_pcie_*.bin | head -n 1)"
cp "${BUILT}" "${OUT_FILE}"
ls -lh "${OUT_FILE}"
echo "Done. Flash with: ./scripts/flash-qspi.sh --docker --uefi-image ${OUT_FILE}"
