#!/usr/bin/env bash
# Flash trimmed headless QSPI firmware (MB1 BCT, MB2 BCT, DTB, Simple PCIe UEFI)
# to a Jetson Orin Nano DevKit running JetPack 7.2.2 / Jetson Linux R39.2.2.
#
# Flashes QSPI only (--qspi-only --no-systemimg); NVMe / SD rootfs is untouched.
# Requires an x86_64 Linux host (Ubuntu 24.04 natively, or any Linux host with
# Docker via --docker) connected to the Jetson over USB in Force Recovery Mode.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BSP_URL="https://developer.nvidia.com/downloads/embedded/L4T/r39_Release_v2.2/release/Jetson_Linux_R39.2.2_aarch64.tbz2"
BSP_TARBALL="Jetson_Linux_R39.2.2_aarch64.tbz2"

BOARD="jetson-orin-nano-devkit-super"
DTB_NAME="tegra234-p3768-0000+p3767-0005-nv-super.dtb"
BOOT_ORDER="BootOrderNvme.dtbo"
WORK_DIR="${REPO_ROOT}/work"
DOCKER_IMAGE="ubuntu:24.04"
USE_DOCKER=0
SPARSE=0
RESTORE_STOCK=0
KEEP_GENERAL_UEFI=0
NO_FLASH=0
UEFI_IMAGE=""
TOS_IMAGE=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --docker                Run inside a privileged Ubuntu 24.04 Docker container
                          (recommended on non-Ubuntu hosts such as Arch/Fedora).
  --docker-image IMAGE    Container image for --docker (default: ${DOCKER_IMAGE}).
  --work-dir DIR          Directory for BSP download/extraction (default: ${WORK_DIR}).
  --board CONFIG          flash.sh board config (default: ${BOARD}).
  --dtb FILE              Kernel/UEFI DTB filename under kernel/dtb/
                          (default: ${DTB_NAME}).
  --boot-order DTBO       UEFI boot order overlay (default: ${BOOT_ORDER};
                          alternatives: BootOrderSD.dtbo, BootOrderUsb.dtbo).
  --sparse                Pass --sparseupdate to flash.sh (fast ~68s re-flash
                          after an initial R39.2.2 QSPI flash).
  --uefi-image PATH       Flash a custom UEFI binary (e.g. built by
                          scripts/build-headless-uefi.sh) instead of
                          uefi_t23x_simple_pcie.bin.
  --tos-image PATH        Flash a custom 16 MiB TZDRAM OP-TEE image (built by
                          scripts/build-optee-16m.sh) and shrink CARVEOUT_TZDRAM
                          from 64 MiB to 16 MiB (+48 MiB).
  --keep-general-uefi     Keep stock uefi_t23x_general.bin and 64 MiB CARVEOUT_UEFI
                          instead of switching to uefi_t23x_simple_pcie.bin (24 MiB).
  --restore-stock         Restore untouched NVIDIA R39.2.2 QSPI firmware.
  --no-flash              Dry-run offline build only (validates BCT/DTB without USB).
  -h, --help              Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --docker) USE_DOCKER=1; shift ;;
        --docker-image) DOCKER_IMAGE="$2"; shift 2 ;;
        --work-dir) WORK_DIR="$2"; shift 2 ;;
        --board) BOARD="$2"; shift 2 ;;
        --dtb) DTB_NAME="$2"; shift 2 ;;
        --boot-order) BOOT_ORDER="$2"; shift 2 ;;
        --sparse) SPARSE=1; shift ;;
        --uefi-image) UEFI_IMAGE="$2"; shift 2 ;;
        --tos-image) TOS_IMAGE="$2"; shift 2 ;;
        --keep-general-uefi) KEEP_GENERAL_UEFI=1; shift ;;
        --restore-stock) RESTORE_STOCK=1; shift ;;
        --no-flash) NO_FLASH=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

mkdir -p "${WORK_DIR}"
WORK_DIR="$(cd "${WORK_DIR}" && pwd)"

if [[ "${USE_DOCKER}" -eq 1 ]]; then
    if ! command -v docker >/dev/null 2>&1; then
        echo "Error: docker not found on PATH." >&2
        exit 1
    fi
    INNER_ARGS=(
        "--work-dir" "/work"
        "--board" "${BOARD}"
        "--dtb" "${DTB_NAME}"
        "--boot-order" "${BOOT_ORDER}"
    )
    DOCKER_MOUNTS=()
    if [[ -n "${UEFI_IMAGE}" ]]; then
        UEFI_ABS="$(readlink -f "${UEFI_IMAGE}")"
        DOCKER_MOUNTS+=("-v" "${UEFI_ABS}:/custom/uefi.bin:ro")
        INNER_ARGS+=("--uefi-image" "/custom/uefi.bin")
    fi
    if [[ -n "${TOS_IMAGE}" ]]; then
        TOS_ABS="$(readlink -f "${TOS_IMAGE}")"
        DOCKER_MOUNTS+=("-v" "${TOS_ABS}:/custom/tos.img:ro")
        INNER_ARGS+=("--tos-image" "/custom/tos.img")
    fi
    [[ "${SPARSE}" -eq 1 ]] && INNER_ARGS+=("--sparse")
    [[ "${KEEP_GENERAL_UEFI}" -eq 1 ]] && INNER_ARGS+=("--keep-general-uefi")
    [[ "${RESTORE_STOCK}" -eq 1 ]] && INNER_ARGS+=("--restore-stock")
    [[ "${NO_FLASH}" -eq 1 ]] && INNER_ARGS+=("--no-flash")

    exec docker run --rm --privileged --network host \
        -v /dev:/dev \
        -v "${REPO_ROOT}:/repo:ro" \
        -v "${WORK_DIR}:/work" \
        "${DOCKER_MOUNTS[@]}" \
        -e USER=root \
        "${DOCKER_IMAGE}" \
        bash -c '
            set -euo pipefail
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq \
                curl lbzip2 bzip2 device-tree-compiler libxml2-utils \
                python3-yaml cpio lz4 zstd usbutils binutils file kmod udev >/dev/null
            exec /repo/scripts/flash-qspi.sh "$@"
        ' -- "${INNER_ARGS[@]}"
fi

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root (or pass --docker): sudo $0 ..." >&2
    exit 1
fi

export USER=root

for cmd in curl tar dtc fdtput python3; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
        echo "Error: required tool '${cmd}' is missing. Install dependencies or pass --docker." >&2
        exit 1
    fi
done

if [[ "${NO_FLASH}" -eq 0 ]]; then
    if ! lsusb | grep -qi "0955:7523"; then
        echo "Error: Jetson Orin Nano in Force Recovery Mode (0955:7523) not detected on USB." >&2
        echo "Put the Jetson into Force Recovery Mode (or run sudo scripts/enter-recovery.sh on it) and retry." >&2
        exit 1
    fi
fi

# 1. Download and extract official NVIDIA R39.2.2 BSP (cached in WORK_DIR)
cd "${WORK_DIR}"
if [[ ! -f "${BSP_TARBALL}" ]]; then
    echo "Downloading ${BSP_TARBALL} from NVIDIA..."
    curl -fL --retry 3 -o "${BSP_TARBALL}.part" "${BSP_URL}"
    mv "${BSP_TARBALL}.part" "${BSP_TARBALL}"
fi

if [[ ! -d "${WORK_DIR}/Linux_for_Tegra" ]]; then
    echo "Extracting ${BSP_TARBALL}..."
    if command -v lbzip2 >/dev/null 2>&1; then
        tar -I lbzip2 -xf "${BSP_TARBALL}"
    else
        tar -xjf "${BSP_TARBALL}"
    fi
fi

L4T="${WORK_DIR}/Linux_for_Tegra"
cd "${L4T}"

MB1_DST="bootloader/generic/BCT/tegra234-mb1-bct-misc-p3767-0000.dts"
MB2_DST="bootloader/generic/BCT/tegra234-mb2-bct-misc-p3767-0000.dts"
DTB_DST="kernel/dtb/${DTB_NAME}"
CARVEOUT_DTBO="kernel/dtb/tegra234-carveouts.dtbo"
UEFI_GEN="bootloader/uefi_bins/uefi_t23x_general.bin"
UEFI_SIMPLE="bootloader/uefi_bins/uefi_t23x_simple_pcie.bin"
TOS_DST="bootloader/tos-optee_t234.img"

for f in "${MB1_DST}" "${MB2_DST}" "${DTB_DST}" "${CARVEOUT_DTBO}" "${UEFI_GEN}" "${TOS_DST}"; do
    if [[ ! -f "${f}" ]]; then
        echo "Error: expected BSP file not found: ${L4T}/${f}" >&2
        exit 1
    fi
    if [[ ! -f "${f}.orig" ]]; then
        cp "${f}" "${f}.orig"
    fi
done

# 2. Apply either stock restore or trimmed headless configuration
if [[ "${RESTORE_STOCK}" -eq 1 ]]; then
    echo "Restoring untouched NVIDIA R39.2.2 BCT, DTB, DTBO, OP-TEE, and General UEFI..."
    for f in "${MB1_DST}" "${MB2_DST}" "${DTB_DST}" "${CARVEOUT_DTBO}" "${UEFI_GEN}" "${TOS_DST}"; do
        cp "${f}.orig" "${f}"
    done
else
    echo "Applying trimmed headless MB1/MB2 BCTs..."
    cp "${REPO_ROOT}/bct/r39.2.2/p3767-0000/tegra234-mb1-bct-misc-p3767-0000.dts" "${MB1_DST}"
    cp "${REPO_ROOT}/bct/r39.2.2/p3767-0000/tegra234-mb2-bct-misc-p3767-0000.dts" "${MB2_DST}"

    if [[ -n "${TOS_IMAGE}" ]]; then
        echo "Installing custom 16 MiB TZDRAM OP-TEE image (${TOS_IMAGE}) and shrinking CARVEOUT_TZDRAM to 16 MiB..."
        cp "${TOS_IMAGE}" "${TOS_DST}"
        python3 - "${MB1_DST}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text()
tzdram_block = """\t\t\taux_info@CARVEOUT_TZDRAM {
\t\t\t\tpref_base = <0x0 0xbe000000>;
\t\t\t\tsize = <0x0 0x1000000>;
\t\t\t\talignment = <0x0 0x200000>;
\t\t\t};

\t\t\taux_info@CARVEOUT_UEFI {"""
assert "aux_info@CARVEOUT_UEFI {" in txt
txt = txt.replace("\t\t\taux_info@CARVEOUT_UEFI {", tzdram_block, 1)
p.write_text(txt)
PY
    else
        cp "${TOS_DST}.orig" "${TOS_DST}"
    fi

    if [[ -n "${UEFI_IMAGE}" ]]; then
        echo "Installing custom headless UEFI image (${UEFI_IMAGE})..."
        cp "${UEFI_IMAGE}" "${UEFI_GEN}"
        cp "${UEFI_IMAGE}" "bootloader/uefi_t23x_general.bin"
    elif [[ "${KEEP_GENERAL_UEFI}" -eq 1 ]]; then
        echo "Keeping stock uefi_t23x_general.bin and 64 MiB CARVEOUT_UEFI..."
        cp "${UEFI_GEN}.orig" "${UEFI_GEN}"
        python3 - "${MB1_DST}" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text()
txt = re.sub(
    r"(aux_info@CARVEOUT_UEFI\s*\{[^}]*size\s*=\s*<0x0\s+)0x[0-9a-fA-F]+(>)",
    r"\g<1>0x4000000\g<2>",
    txt,
)
p.write_text(txt)
PY
    else
        echo "Selecting NVIDIA uefi_t23x_simple_pcie.bin (with 24 MiB CARVEOUT_UEFI)..."
        cp "${UEFI_SIMPLE}" "${UEFI_GEN}"
    fi

    echo "Patching ${DTB_DST} to disable unused display/DCE/RCE/camera/audio/NVDEC nodes..."
    cp "${DTB_DST}.orig" "${DTB_DST}"
    DISABLE_NODES=(
        "/dce@d800000"
        "/display@13800000"
        "/rtcpu@bc00000"
        "/tegra-rtcpu-trace"
        "/tegra-capture-vi"
        "/tegra-capture-isp"
        "/bus@0/aconnect@2900000"
        "/bus@0/host1x@13e00000/vi0@15c00000"
        "/bus@0/host1x@13e00000/vi1@14c00000"
        "/bus@0/host1x@13e00000/isp@14800000"
        "/bus@0/host1x@13e00000/isp-thi@14b00000"
        "/bus@0/host1x@13e00000/nvcsi@15a00000"
        "/bus@0/host1x@13e00000/nvdec@15480000"
    )
    for node in "${DISABLE_NODES[@]}"; do
        fdtput -t s "${DTB_DST}" "${node}" status disabled 2>/dev/null || true
    done

    echo "Disabling ramoops_carveout in ${CARVEOUT_DTBO}..."
    cp "${CARVEOUT_DTBO}.orig" "${CARVEOUT_DTBO}"
    fdtput -t s "${CARVEOUT_DTBO}" /fragment@0/__overlay__/reserved-memory/ramoops_carveout status disabled
fi

# 3. Flash QSPI only (NVMe / SD rootfs is never modified)
FLASH_ARGS=(
    "--qspi-only"
    "--no-systemimg"
    "-c" "bootloader/generic/cfg/flash_t234_qspi.xml"
)
[[ "${SPARSE}" -eq 1 ]] && FLASH_ARGS+=("--sparseupdate")
if [[ "${NO_FLASH}" -eq 1 ]]; then
    FLASH_ARGS+=("--no-flash")
    export BOARDID="${BOARDID:-3767}"
    export BOARDSKU="${BOARDSKU:-0005}"
    export FAB="${FAB:-300}"
    export CHIP_SKU="${CHIP_SKU:-00:00:00:D5}"
fi

echo "Running: ADDITIONAL_DTB_OVERLAY=${BOOT_ORDER} ./flash.sh ${FLASH_ARGS[*]} ${BOARD} nvme0n1p1"
ADDITIONAL_DTB_OVERLAY="${BOOT_ORDER}" ./flash.sh "${FLASH_ARGS[@]}" "${BOARD}" nvme0n1p1
