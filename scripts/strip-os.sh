#!/usr/bin/env bash
# Strip Ubuntu / JetPack OS overhead on a headless compute-only Jetson Orin Nano.
#
# Run on the Jetson itself as root:
#   sudo ./scripts/strip-os.sh
#
# By default this applies safe headless compute optimizations that preserve your
# current networking stack (NetworkManager or systemd-networkd) and `sudo reboot`:
#   - Blacklists display/DCE/camera/audio/BT modules (keeps nvgpu + tegra_drm for CUDA)
#   - Disables & drains nvmap page pools after boot (nvmap-no-pool.service)
#   - Trims nvgpu ROP Compression Bit Cache (CBC) before GPU poweron (+30.5 MiB)
#   - Sets vm.min_free_kbytes = 8192, vm.lowmem_reserve_ratio = 2048 2048 32 0 0,
#     and journald Storage=none
#   - Switches systemd default target to multi-user.target (no desktop GUI)
#   - Configures cma=16M swiotlb=512 in /boot/extlinux/extlinux.conf (preserving
#     a backup entry without cma=16M)
#   - Masks desktop/printer/bluetooth/snapd/camera services
#
# Optional --mask-all additionally masks NetworkManager, systemd-resolved,
# systemd-logind, and systemd-timesyncd (drops idle AnonPages to ~28 MiB).
# Only use --mask-all after configuring systemd-networkd + wpa_supplicant and a
# static /etc/resolv.conf.
#
# Optional --emulated-uefi-vars also masks nv-l4t-bootloader-config.service
# (recommended when using custom headless UEFI built with CONFIG_VARIABLE_EMULATED=y).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CMA_SIZE="16M"
SWIOTLB_SLOTS="512"
MASK_DESKTOP=1
MASK_ALL=0
MASK_BL_CONFIG=0
FORCE_MASK_NETWORK=0
SKIP_EXTLINUX=0
SKIP_INITRD=0

usage() {
    cat <<EOF
Usage: sudo $(basename "$0") [options]

Options:
  --cma SIZE               Kernel CMA pool size (default: ${CMA_SIZE}; empirical floor on Orin Nano).
  --swiotlb SLOTS          swiotlb slot count (default: ${SWIOTLB_SLOTS} = 1 MiB).
  --skip-extlinux          Do not modify /boot/extlinux/extlinux.conf.
  --skip-initrd            Do not build /boot/initrd-switchroot (skips +30 MiB ramfs reclaim).
  --no-mask                Do not mask any systemd units.
  --mask-all               Also mask NetworkManager, systemd-resolved, systemd-logind,
                           and systemd-timesyncd (requires systemd-networkd active).
  --emulated-uefi-vars     Mask nv-l4t-bootloader-config.service (for headless UEFI
                           builds using CONFIG_VARIABLE_EMULATED=y).
  --force-mask-network     Allow --mask-all even if systemd-networkd is not yet active.
  -h, --help               Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cma) CMA_SIZE="$2"; shift 2 ;;
        --swiotlb) SWIOTLB_SLOTS="$2"; shift 2 ;;
        --skip-extlinux) SKIP_EXTLINUX=1; shift ;;
        --skip-initrd) SKIP_INITRD=1; shift ;;
        --no-mask) MASK_DESKTOP=0; shift ;;
        --mask-all) MASK_ALL=1; shift ;;
        --emulated-uefi-vars) MASK_BL_CONFIG=1; shift ;;
        --force-mask-network) FORCE_MASK_NETWORK=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo $0" >&2
    exit 1
fi

if [[ "${MASK_ALL}" -eq 1 && "${FORCE_MASK_NETWORK}" -eq 0 ]]; then
    if ! systemctl is-active --quiet systemd-networkd.service; then
        echo "Refusing --mask-all: systemd-networkd.service is not active." >&2
        echo "Configure systemd-networkd (and wpa_supplicant / static /etc/resolv.conf) first," >&2
        echo "or pass --force-mask-network if you have console access." >&2
        exit 1
    fi
fi

echo "Installing headless modprobe blacklist, sysctl, journald, nvgpu CBC trim, and nvmap-no-pool.service..."
install -Dm644 "${REPO_ROOT}/os/modprobe.d/99-headless-no-display.conf" \
    /etc/modprobe.d/99-headless-no-display.conf
install -Dm644 "${REPO_ROOT}/os/sysctl.d/99-lowmem.conf" \
    /etc/sysctl.d/99-lowmem.conf
install -Dm644 "${REPO_ROOT}/os/journald.conf.d/99-no-storage.conf" \
    /etc/systemd/journald.conf.d/99-no-storage.conf
install -Dm644 "${REPO_ROOT}/os/systemd/nvmap-no-pool.service" \
    /etc/systemd/system/nvmap-no-pool.service
install -Dm755 "${REPO_ROOT}/os/scripts/nvgpu-trim-cbc.sh" \
    /usr/local/sbin/nvgpu-trim-cbc.sh
install -Dm644 "${REPO_ROOT}/os/udev/99-nvgpu-comptag.rules" \
    /etc/udev/rules.d/99-nvgpu-comptag.rules
install -Dm644 "${REPO_ROOT}/os/systemd/nvpmodel-trim-cbc.conf" \
    /etc/systemd/system/nvpmodel.service.d/10-trim-cbc.conf

sysctl --system >/dev/null
udevadm control --reload-rules 2>/dev/null || true
systemctl daemon-reload
systemctl enable --now nvmap-no-pool.service
systemctl set-default multi-user.target

if [[ "${MASK_BL_CONFIG}" -eq 1 ]]; then
    echo "Masking nv-l4t-bootloader-config.service (emulated UEFI variables)..."
    systemctl disable nv-l4t-bootloader-config.service 2>/dev/null || true
    rm -f /etc/systemd/system/nv-l4t-bootloader-config.service
    systemctl mask nv-l4t-bootloader-config.service 2>/dev/null || true
fi

if [[ "${MASK_DESKTOP}" -eq 1 ]]; then
    echo "Masking desktop, bluetooth, audio, camera, and snapd services..."
    SAFE_MASK_UNITS=(
        accounts-daemon.service
        alsa-utils.service
        avahi-daemon.service
        avahi-daemon.socket
        bluetooth.service
        colord.service
        fwupd.service
        gdm.service
        gdm3.service
        gnome-remote-desktop.service
        lpd.service
        ModemManager.service
        nvargus-daemon.service
        polkit.service
        saned.service
        snapd.service
        snapd.socket
        systemd-oomd.service
        systemd-sysupdate.timer
        systemd-sysupdate-reboot.timer
        udisks2.service
        upower.service
        x11-common.service
    )
    for unit in "${SAFE_MASK_UNITS[@]}"; do
        systemctl stop "${unit}" 2>/dev/null || true
        systemctl mask "${unit}" 2>/dev/null || true
    done
fi

if [[ "${MASK_ALL}" -eq 1 ]]; then
    echo "Masking NetworkManager, systemd-resolved, systemd-logind, and systemd-timesyncd..."
    AGGRESSIVE_MASK_UNITS=(
        NetworkManager.service
        NetworkManager-wait-online.service
        dbus-org.freedesktop.login1.service
        systemd-logind.service
        systemd-networkd-wait-online.service
        systemd-resolved.service
        systemd-timesyncd.service
    )
    for unit in "${AGGRESSIVE_MASK_UNITS[@]}"; do
        systemctl stop "${unit}" 2>/dev/null || true
        systemctl mask "${unit}" 2>/dev/null || true
    done
    echo "Note: with systemd-logind masked, use 'sudo systemctl --force reboot' to reboot."
fi

INITRD_TARGET="/boot/initrd"
if [[ "${SKIP_INITRD}" -eq 0 && -f /boot/initrd ]]; then
    echo "Building /boot/initrd-switchroot to free leaked ~30 MiB initramfs ramfs..."
    TMP_IR="$(mktemp -d /tmp/initrd-switchroot.XXXXXX)"
    (
        cd "${TMP_IR}"
        zcat /boot/initrd | cpio -id --quiet
        python3 - "${TMP_IR}/init" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
old = """mount -o bind /proc /mnt/proc;
mount -o bind /sys /mnt/sys;
mount -o bind /dev/ /mnt/dev;
cd /mnt;

echo "Switching from initrd to actual rootfs" > /dev/kmsg;
mount --no-mtab --move . /
exec chroot . /sbin/init 2;"""
new = """umount /sys/kernel/debug 2>/dev/null || true;
mount --move /proc /mnt/proc;
mount --move /sys /mnt/sys;
mount --move /dev /mnt/dev;

echo "Switching from initrd to actual rootfs (switch_root)" > /dev/kmsg;
exec /usr/bin/busybox switch_root /mnt /sbin/init 2;"""
if old in s:
    p.write_text(s.replace(old, new, 1))
else:
    print("Note: /boot/initrd init tail differs from stock R39.2.2; leaving unchanged.", file=sys.stderr)
    sys.exit(2)
PY
        find . | cpio -H newc -o --quiet | gzip -9 > /boot/initrd-switchroot
    ) && INITRD_TARGET="/boot/initrd-switchroot" || true
    rm -rf "${TMP_IR}"
fi

if [[ "${SKIP_EXTLINUX}" -eq 0 ]]; then
    EXTLINUX="/boot/extlinux/extlinux.conf"
    if [[ ! -f "${EXTLINUX}" ]]; then
        echo "Warning: ${EXTLINUX} not found; skipping kernel cmdline update." >&2
    else
        BACKUP="${EXTLINUX}.bak.$(date +%Y%m%d-%H%M%S)"
        cp "${EXTLINUX}" "${BACKUP}"
        echo "Backed up ${EXTLINUX} -> ${BACKUP}"

        python3 - "${EXTLINUX}" "${CMA_SIZE}" "${SWIOTLB_SLOTS}" "${INITRD_TARGET}" <<'PY'
import re, sys
from pathlib import Path

path = Path(sys.argv[1])
cma = sys.argv[2]
swiotlb = sys.argv[3]
initrd_target = sys.argv[4]
lines = path.read_text().splitlines()

# Find primary APPEND and INITRD lines
primary_idx = None
primary_initrd_idx = None
in_primary = False
for i, line in enumerate(lines):
    s = line.strip()
    if s.startswith("LABEL "):
        in_primary = (s == "LABEL primary")
    elif in_primary and s.startswith("INITRD "):
        primary_initrd_idx = i
    elif in_primary and s.startswith("APPEND "):
        primary_idx = i
        break

if primary_idx is None:
    print("Could not find LABEL primary / APPEND line in extlinux.conf", file=sys.stderr)
    sys.exit(1)

if primary_initrd_idx is not None and initrd_target != "/boot/initrd":
    indent = lines[primary_initrd_idx][: len(lines[primary_initrd_idx]) - len(lines[primary_initrd_idx].lstrip())]
    lines[primary_initrd_idx] = f"{indent}INITRD {initrd_target}"

orig_append = lines[primary_idx]
new_append = re.sub(r"\bcma=\S+", "", orig_append)
new_append = re.sub(r"\bswiotlb=\S+", "", new_append)
new_append = re.sub(r"\s{2,}", " ", new_append).rstrip()
new_append = f"{new_append} cma={cma} swiotlb={swiotlb}"
lines[primary_idx] = new_append

# Add a backup label if not already present
has_backup = any(l.strip() == "LABEL backup" for l in lines)
if not has_backup:
    backup_append = re.sub(r"\bcma=\S+", "", orig_append)
    backup_append = re.sub(r"\s{2,}", " ", backup_append).rstrip()
    lines.extend([
        "",
        "LABEL backup",
        "      MENU LABEL backup kernel (default CMA)",
        "      LINUX /boot/Image",
        "      INITRD /boot/initrd",
        f"      {backup_append.lstrip()}",
    ])

path.write_text("\n".join(lines) + "\n")
print(f"Updated {path} primary APPEND with cma={cma} swiotlb={swiotlb} and INITRD {initrd_target}")
PY
    fi
fi

echo "Done. Reboot the Jetson to apply kernel cmdline and module blacklists."
