#!/usr/bin/env bash
# Reboot a running Jetson directly into USB Force Recovery Mode (0955:7523)
# without touching the physical recovery jumper or button.
#
# Uses Linux reboot(LINUX_REBOOT_CMD_RESTART2, "forced-recovery") directly via
# python3 ctypes so it still works when systemd-logind is masked.

set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo $0" >&2
    exit 1
fi

ARCH="$(uname -m)"
if [[ "${ARCH}" != "aarch64" ]]; then
    echo "Expected aarch64 Jetson target, got ${ARCH}" >&2
    exit 1
fi

echo "Syncing filesystems and rebooting into USB Force Recovery Mode..."
sync
nohup python3 -c '
import ctypes, time
time.sleep(0.5)
libc = ctypes.CDLL("libc.so.6")
# ARM64 SYS_reboot = 142
# LINUX_REBOOT_MAGIC1 = 0xfee1dead
# LINUX_REBOOT_MAGIC2 = 672274793 (0x28121969)
# LINUX_REBOOT_CMD_RESTART2 = 0xa1b2c3d4
libc.syscall(142, 0xfee1dead, 672274793, 0xa1b2c3d4, b"forced-recovery")
' >/dev/null 2>&1 &
