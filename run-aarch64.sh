#!/bin/bash
# Fast build + run cycle for Vinix aarch64 in QEMU
# Usage: ./run-aarch64.sh [--no-build] [--serial] [--virtio-gpu]
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
KERNEL_DIR="$SCRIPT_DIR/kernel"
BOOT_DIR="$SCRIPT_DIR/boot-image"
BOOT_DISK="$BOOT_DIR/boot.img"
OVMF_VARS="/tmp/vinix-efivars.fd"
INIT_DIR="$SCRIPT_DIR/build-support/init-aarch64"
LIMINE_VERSION="9.3.0"

NO_BUILD=0
SERIAL_ONLY=0
VIRTIO_GPU=0
for arg in "$@"; do
    case "$arg" in
        --no-build)   NO_BUILD=1 ;;
        --serial)     SERIAL_ONLY=1 ;;
        --virtio-gpu) VIRTIO_GPU=1 ;;
    esac
done

# ── Build init program (fallback if no busybox userland) ──
INITRAMFS="$INIT_DIR/initramfs.tar"
if [ "$NO_BUILD" -eq 0 ] && [ ! -f "$INITRAMFS" ]; then
    echo "==> Building minimal init program..."
    echo "    (Run ./build-userland-aarch64.sh for full busybox userland)"
    mkdir -p "$INIT_DIR"
    clang -target aarch64-linux-none -nostdlib -ffreestanding -O2 -c \
        -o /tmp/vinix-init.o "$INIT_DIR/init.c"
    ld.lld -m aarch64elf --nostdlib -static \
        -o "$INIT_DIR/init" /tmp/vinix-init.o
fi

# ── Build kernel ──
if [ "$NO_BUILD" -eq 0 ]; then
    echo "==> Building kernel..."
    make -C "$KERNEL_DIR" CC=clang ARCH=aarch64 -j$(sysctl -n hw.ncpu) 2>&1 | tail -3
fi

if [ ! -f "$KERNEL_DIR/bin/vinix" ]; then
    echo "ERROR: kernel/bin/vinix not found. Build failed?"
    exit 1
fi

mkdir -p "$BOOT_DIR"

# ── Ensure Limine BOOTAA64.EFI is available ──
LIMINE_EFI="$BOOT_DIR/limine-bin/BOOTAA64.EFI"
if [ ! -f "$LIMINE_EFI" ]; then
    echo "==> BOOTAA64.EFI not found, building Limine ${LIMINE_VERSION}..."
    LIMINE_SRC_DIR="$BOOT_DIR/limine-src-${LIMINE_VERSION}"
    if [ ! -d "$LIMINE_SRC_DIR" ]; then
        TMPDIR="$(mktemp -d)"
        curl -sL "https://github.com/limine-bootloader/limine/releases/download/v${LIMINE_VERSION}/limine-${LIMINE_VERSION}.tar.gz" | tar xz -C "$TMPDIR"
        mv "$TMPDIR/limine-${LIMINE_VERSION}" "$LIMINE_SRC_DIR"
        rm -rf "$TMPDIR"
    fi

    export PATH="/opt/homebrew/opt/llvm/bin:$PATH"
    (
        cd "$LIMINE_SRC_DIR"
        ./configure --enable-uefi-aarch64 --enable-uefi-cd --disable-bios --disable-bios-cd --disable-bios-pxe >/tmp/vinix-limine-config.log 2>&1
        make -j"$(sysctl -n hw.ncpu)" >/tmp/vinix-limine-make.log 2>&1
    ) || {
        echo "ERROR: Failed to build Limine BOOTAA64.EFI"
        echo "See logs: /tmp/vinix-limine-config.log and /tmp/vinix-limine-make.log"
        exit 1
    }

    mkdir -p "$BOOT_DIR/limine-bin"
    cp "$LIMINE_SRC_DIR/bin/BOOTAA64.EFI" "$LIMINE_EFI"
fi

# ── Find UEFI firmware from QEMU installation ──
OVMF=$(find /opt/homebrew -name "edk2-aarch64-code.fd" 2>/dev/null | head -1)
if [ -z "$OVMF" ]; then
    echo "ERROR: edk2-aarch64-code.fd not found."
    echo "Install: brew install qemu"
    exit 1
fi

# ── Create fresh EFI vars for each run ──
# QEMU modifies efivars during boot, so we always start from a clean template.
# Using the proper NVRAM template is critical: a zeroed-out file breaks GOP
# initialization (no framebuffer).
OVMF_VARS_TEMPLATE=$(find /opt/homebrew -name "edk2-arm-vars.fd" 2>/dev/null | head -1)
if [ -n "$OVMF_VARS_TEMPLATE" ]; then
    cp "$OVMF_VARS_TEMPLATE" "$OVMF_VARS"
else
    echo "WARNING: edk2-arm-vars.fd template not found, GOP/framebuffer may not work"
    dd if=/dev/zero of="$OVMF_VARS" bs=1m count=64 2>/dev/null
fi

# ── Create/update boot disk (fast: only mcopy the kernel) ──
if [ ! -f "$BOOT_DISK" ]; then
    echo "==> Creating boot disk image (one-time)..."
    dd if=/dev/zero of="$BOOT_DISK" bs=1m count=512 2>/dev/null
    mformat -F -i "$BOOT_DISK" ::
    mmd -i "$BOOT_DISK" ::/EFI
    mmd -i "$BOOT_DISK" ::/EFI/BOOT
    mmd -i "$BOOT_DISK" ::/boot

    if [ ! -f "$LIMINE_EFI" ]; then
        echo "ERROR: BOOTAA64.EFI not found at $LIMINE_EFI"
        exit 1
    fi
    mcopy -i "$BOOT_DISK" "$LIMINE_EFI" ::/EFI/BOOT/BOOTAA64.EFI

    mcopy -i "$BOOT_DISK" "$SCRIPT_DIR/build-support/limine.conf" ::/boot/limine.conf

    tar cf /tmp/vinix-initramfs.tar --files-from /dev/null
    mcopy -i "$BOOT_DISK" /tmp/vinix-initramfs.tar ::/boot/initramfs.tar
fi

# ── Build initramfs with /sbin/init ──
if [ -f "$INITRAMFS" ]; then
    # Use pre-built initramfs from build-userland-aarch64.sh (busybox)
    echo "==> Using busybox initramfs..."
    mcopy -o -i "$BOOT_DISK" "$INITRAMFS" ::/boot/initramfs.tar
elif [ -f "$INIT_DIR/init" ]; then
    # Fallback: minimal init only
    echo "==> Creating minimal initramfs with /sbin/init..."
    INITRAMFS_STAGING="/tmp/vinix-initramfs-staging"
    rm -rf "$INITRAMFS_STAGING"
    mkdir -p "$INITRAMFS_STAGING/sbin"
    cp "$INIT_DIR/init" "$INITRAMFS_STAGING/sbin/init"
    chmod +x "$INITRAMFS_STAGING/sbin/init"
    COPYFILE_DISABLE=1 tar --format=ustar -cf /tmp/vinix-initramfs.tar -C "$INITRAMFS_STAGING" .
    mcopy -o -i "$BOOT_DISK" /tmp/vinix-initramfs.tar ::/boot/initramfs.tar
    rm -rf "$INITRAMFS_STAGING"
fi

# ── Update kernel (the only step on rebuilds) ──
echo "==> Copying kernel to boot disk..."
mcopy -o -i "$BOOT_DISK" "$KERNEL_DIR/bin/vinix" ::/boot/vinix

# ── Launch QEMU ──
echo "==> Starting QEMU (Ctrl-A X to quit)..."

if [ "$SERIAL_ONLY" -eq 1 ]; then
    # Use -display none (not -nographic) to keep ramfb for framebuffer/GOP
    # while hiding the QEMU window. -nographic removes display devices entirely.
    DISPLAY_FLAGS="-device ramfb -display none -serial stdio -monitor none"
elif [ "$VIRTIO_GPU" -eq 1 ]; then
    DISPLAY_FLAGS="-device virtio-gpu-pci -serial stdio"
else
    DISPLAY_FLAGS="-device ramfb -serial stdio"
fi

ACCEL_FLAGS="-accel hvf -cpu host"
if [ "${USE_TCG:-0}" -eq 1 ]; then
    ACCEL_FLAGS="-accel tcg -cpu cortex-a72"
fi

exec qemu-system-aarch64 \
    -machine virt,gic-version=3 \
    $ACCEL_FLAGS \
    -m 2048 \
    -smp 2 \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    -drive format=raw,file="$BOOT_DISK" \
    -device virtio-keyboard-device \
    $DISPLAY_FLAGS \
    -no-reboot
