#!/bin/bash
# Deploy Vinix ARM64 boot files to an already-mounted EFI System Partition.
# Usage: ./deploy-m1-efi.sh /path/to/mounted/esp

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ESP_MOUNT="${1:-}"

if [ -z "$ESP_MOUNT" ]; then
    echo "usage: $0 <mounted_esp_path>"
    exit 1
fi

if [ ! -d "$ESP_MOUNT" ]; then
    echo "error: ESP mount path does not exist: $ESP_MOUNT"
    exit 1
fi

KERNEL="$SCRIPT_DIR/kernel/bin/vinix"
INITRAMFS="$SCRIPT_DIR/build-support/init-aarch64/initramfs.tar"
LIMINE_EFI="$SCRIPT_DIR/boot-image/limine-bin/BOOTAA64.EFI"
LIMINE_CONF="$SCRIPT_DIR/build-support/limine.conf"

for f in "$KERNEL" "$INITRAMFS" "$LIMINE_EFI" "$LIMINE_CONF"; do
    if [ ! -f "$f" ]; then
        echo "error: missing required file: $f"
        exit 1
    fi
done

mkdir -p "$ESP_MOUNT/EFI/BOOT"
mkdir -p "$ESP_MOUNT/boot"

if [ -f "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI" ]; then
    cp "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI.bak"
fi

cp "$LIMINE_EFI" "$ESP_MOUNT/EFI/BOOT/BOOTAA64.EFI"
cp "$LIMINE_CONF" "$ESP_MOUNT/boot/limine.conf"
cp "$KERNEL" "$ESP_MOUNT/boot/vinix"
cp "$INITRAMFS" "$ESP_MOUNT/boot/initramfs.tar"

sync
echo "Deployed Vinix boot files to: $ESP_MOUNT"
