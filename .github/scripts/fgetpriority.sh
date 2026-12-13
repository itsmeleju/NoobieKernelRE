#!/usr/bin/env bash
# ==============================================================================
# fgetpriority.sh — Embed aerath-stuff/fgetpriority into kernel tree for commit
# ==============================================================================
set -euo pipefail

KERNEL_ARCH="${KERNEL_ARCH:-arm64}"
DEFCONFIG_NAME="${DEFCONFIG_NAME:-Noobie_SUSFS_defconfig}"
AUTO_COMMIT="${AUTO_COMMIT:-0}" # Set AUTO_COMMIT=1 to auto-commit after patching

if [[ ! -f "Makefile" || ! -d "drivers" ]]; then
    echo "[ERROR] Run this script from your kernel root directory." >&2
    exit 1
fi

if grep -q "fgetpriority" drivers/Kconfig; then
    echo "[-] Kernel already has fgetpriority embedded, skipped."
    exit 0
fi

# Clone upstream fgetpriority
rm -rf fgetpriority
git clone --depth=1 https://github.com/aerath-stuff/fgetpriority.git fgetpriority

# Strip nested .git folder so files can be committed directly into your kernel repo
rm -rf fgetpriority/.git

# Locate Kconfig (either fgetpriority/kernel or repository root)
SRC="fgetpriority/kernel"
[[ -f "$SRC/Kconfig" ]] || SRC="fgetpriority"
if [[ ! -f "$SRC/Kconfig" ]]; then
    echo "[ERROR] fgetpriority Kconfig not found in cloned repository." >&2
    exit 1
fi

# Symlink into drivers/ and wire Kconfig + Makefile
ln -sfn "../$SRC" drivers/fgetpriority
grep -q "CONFIG_FGETPRIORITY" drivers/Makefile || \
    echo 'obj-$(CONFIG_FGETPRIORITY) += fgetpriority/' >> drivers/Makefile
grep -q "drivers/fgetpriority/Kconfig" drivers/Kconfig || \
    sed -i '/^endmenu/i source "drivers/fgetpriority/Kconfig"' drivers/Kconfig

# Enable CONFIG_FGETPRIORITY=y in target defconfig if found
DEFCONFIG_PATH="arch/${KERNEL_ARCH}/configs/${DEFCONFIG_NAME}"
if [[ -f "$DEFCONFIG_PATH" ]]; then
    grep -q "^CONFIG_FGETPRIORITY=y" "$DEFCONFIG_PATH" || \
        echo "CONFIG_FGETPRIORITY=y" >> "$DEFCONFIG_PATH"
    echo "[+] Enabled CONFIG_FGETPRIORITY=y in ${DEFCONFIG_PATH}"
else
    echo "[WARN] Defconfig '${DEFCONFIG_PATH}' not found; add CONFIG_FGETPRIORITY=y manually."
fi

echo "[+] Patched fgetpriority into kernel successfully."

if [[ "$AUTO_COMMIT" == "1" ]]; then
    git add fgetpriority drivers/fgetpriority drivers/Makefile drivers/Kconfig "$DEFCONFIG_PATH" 2>/dev/null || true
    git commit -m "drivers: import fgetpriority and enable CONFIG_FGETPRIORITY"
    echo "[+] Committed fgetpriority to git."
fi