#!/usr/bin/env bash
# Build a custom 16 MiB TZDRAM OP-TEE TOS image (tos-optee_t234_16m.img) for
# Jetson Orin Nano (Tegra234) on JetPack 7.2.2 / Jetson Linux R39.2.2.
#
# Reclaims +48 MiB of physical DRAM when paired with:
#   ./scripts/flash-qspi.sh --docker --tos-image work/tos-optee_t234_16m.img
#
# Note: 8 MiB TZDRAM (0x00780000) fails to boot UEFI/Linux on R39.2.2; 16 MiB
# (0x00f80000) is the minimum verified working size.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SOURCES_URL="https://developer.nvidia.com/downloads/embedded/L4T/r39_Release_v2.2/sources/public_sources.tbz2"
BSP_URL="https://developer.nvidia.com/downloads/embedded/L4T/r39_Release_v2.2/release/Jetson_Linux_R39.2.2_aarch64.tbz2"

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
  --out PATH              Output TOS image path (default: <work-dir>/tos-optee_t234_16m.img).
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
[[ -z "${OUT_FILE}" ]] && OUT_FILE="${WORK_DIR}/tos-optee_t234_16m.img"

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
                build-essential gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
                device-tree-compiler curl lbzip2 bzip2 python3 python3-cryptography \
                python3-pyelftools pkg-config libglib2.0-dev libpixman-1-dev >/dev/null
            exec /repo/scripts/build-optee-16m.sh --work-dir /work --out /work/tos-optee_t234_16m.img
        '
fi

cd "${WORK_DIR}"

if [[ ! -f public_sources.tbz2 ]]; then
    echo "Downloading R39.2.2 public_sources.tbz2 from NVIDIA..."
    curl -fL --retry 3 -o public_sources.tbz2.part "${SOURCES_URL}"
    mv public_sources.tbz2.part public_sources.tbz2
fi

if [[ ! -d Linux_for_Tegra/nv_tegra/tos-scripts ]]; then
    if [[ ! -f Jetson_Linux_R39.2.2_aarch64.tbz2 ]]; then
        echo "Downloading R39.2.2 BSP for gen_tos_part_img.py..."
        curl -fL --retry 3 -o Jetson_Linux_R39.2.2_aarch64.tbz2.part "${BSP_URL}"
        mv Jetson_Linux_R39.2.2_aarch64.tbz2.part Jetson_Linux_R39.2.2_aarch64.tbz2
    fi
    tar -I lbzip2 -xf Jetson_Linux_R39.2.2_aarch64.tbz2 Linux_for_Tegra/nv_tegra/tos-scripts
fi

mkdir -p sources tos_build
if [[ ! -f sources/Linux_for_Tegra/source/atf_t234_src.tbz2 ]]; then
    tar -I lbzip2 -xf public_sources.tbz2 -C sources \
        Linux_for_Tegra/source/atf_t234_src.tbz2 \
        Linux_for_Tegra/source/nvidia-jetson-optee-source.tbz2
fi

cd "${WORK_DIR}/tos_build"
[[ -d arm-trusted-firmware.t234 ]] || tar -I lbzip2 -xf "${WORK_DIR}/sources/Linux_for_Tegra/source/atf_t234_src.tbz2"
[[ -d optee ]] || tar -I lbzip2 -xf "${WORK_DIR}/sources/Linux_for_Tegra/source/nvidia-jetson-optee-source.tbz2"

# Patch CFG_TZDRAM_SIZE for Tegra234: 63.5 MiB (0x03f80000) -> 15.5 MiB (0x00f80000)
# paired with 16 MiB CARVEOUT_TZDRAM (0x1000000) at 0xbe000000.
CONF_MK="optee/optee_os/core/arch/arm/plat-tegra/conf.mk"
python3 - "${CONF_MK}" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text()
# Replace the t234 CFG_TZDRAM_SIZE line (first occurrence in platform-flavor-t234 block)
new_txt, n = re.subn(
    r"(CFG_TZDRAM_SIZE\s*\?=\s*)0x[0-9a-fA-F]+",
    r"\g<1>0x00f80000",
    txt,
    count=1,
)
assert n == 1, f"Failed to patch CFG_TZDRAM_SIZE in {p}"
p.write_text(new_txt)
PY

echo "Building ATF BL31 for Tegra234..."
make -C arm-trusted-firmware.t234 \
    CROSS_COMPILE=aarch64-linux-gnu- \
    PLAT=tegra TARGET_SOC=t234 \
    SPD=opteed \
    BUILD_BASE="${WORK_DIR}/tos_build/atf_out" \
    -j"$(nproc)" bl31

echo "Building OP-TEE OS (16 MiB TZDRAM) for Tegra234..."
make -C optee/optee_os \
    CROSS_COMPILE64=aarch64-linux-gnu- \
    PLATFORM=tegra-t234 \
    CFG_ARM64_core=y \
    CFG_TZDRAM_SIZE=0x00f80000 \
    O="${WORK_DIR}/tos_build/optee_out/t234" \
    -j"$(nproc)"

echo "Compiling tegra234-optee.dtb..."
dtc -I dts -O dtb -o "${WORK_DIR}/tos_build/tegra234-optee.dtb" optee/optee_os/core/arch/arm/plat-tegra/tegra234-optee.dts 2>/dev/null || \
    dtc -I dts -O dtb -o "${WORK_DIR}/tos_build/tegra234-optee.dtb" "$(find optee -name 'tegra234-optee.dts' | head -n 1)"

echo "Packaging ${OUT_FILE}..."
python3 "${WORK_DIR}/Linux_for_Tegra/nv_tegra/tos-scripts/gen_tos_part_img.py" \
    --monitor "${WORK_DIR}/tos_build/atf_out/tegra/t234/release/bl31.bin" \
    --os "${WORK_DIR}/tos_build/optee_out/t234/core/tee-raw.bin" \
    --dtb "${WORK_DIR}/tos_build/tegra234-optee.dtb" \
    --tostype optee \
    "${OUT_FILE}"

ls -lh "${OUT_FILE}"
echo "Done. Flash with: ./scripts/flash-qspi.sh --docker --tos-image ${OUT_FILE}"
