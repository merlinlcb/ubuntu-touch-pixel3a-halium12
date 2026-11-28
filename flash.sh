#!/usr/bin/env bash
# Flashes Ubuntu Touch (this Halium 12 port) to a Pixel 3a (sargo). WIPES THE PHONE.
#
#   ./flash.sh <factory-dir> <images-dir> [stock|ut|all]
#
# <factory-dir>: Google's Android 12.1 factory image for sargo, SP2A.220505.008, unzipped
#                (sargo-sp2a.220505.008-factory-071e368a.zip from https://developers.google.com/android/images)
# <images-dir>:  boot.img, dtbo.img and system.img from this repo's release (unxz system.img.xz) or build
#
# The phone must be in fastboot mode (power + volume down) with an unlocked bootloader.
# "stock" flashes Android 12.1 to slot a (needed once: the port uses its firmware and vendor),
# "ut" flashes Ubuntu Touch over it, "all" (default) does both.
set -euo pipefail
FACTORY="$(realpath "$1")"; IMG="$(realpath "$2")"; STEP="${3:-all}"
wait_fb() { for i in $(seq 1 60); do fastboot devices | grep -q . && return 0; sleep 2; done; echo "No fastboot device"; exit 1; }
for f in boot.img dtbo.img system.img; do [ -f "$IMG/$f" ] || { echo "Missing $IMG/$f"; exit 1; }; done

if [ "$STEP" = all ] || [ "$STEP" = stock ]; then
    wait_fb
    fastboot --set-active=a
    (cd "$FACTORY" && ./flash-all.sh)      # ends with a reboot into Android 12
    echo "Stock Android 12.1 is on slot a. Let it boot once, then reboot to fastboot mode and run: $0 $1 $2 ut"
    [ "$STEP" = stock ] && exit 0
    echo "Waiting for fastboot mode..."; wait_fb
fi

wait_fb
fastboot getvar current-slot 2>&1 | grep -q 'current-slot: a' || fastboot --set-active=a
fastboot reboot fastboot; sleep 10; wait_fb          # fastbootd: needed for the logical partitions
fastboot delete-logical-partition product_a || true  # frees space in super for the bigger system
fastboot delete-logical-partition system_ext_a || true
fastboot flash system_a "$IMG/system.img"
fastboot reboot bootloader; sleep 10; wait_fb
fastboot flash boot_a "$IMG/boot.img"
fastboot flash dtbo_a "$IMG/dtbo.img"
VB="$FACTORY/vbmeta.img"
if [ ! -f "$VB" ]; then
    T="$(mktemp -d)"; unzip -o -q "$FACTORY"/image-sargo-*.zip vbmeta.img -d "$T"; VB="$T/vbmeta.img"
fi
fastboot flash vbmeta_a --disable-verity --disable-verification "$VB"
fastboot format:ext4 userdata
fastboot reboot
echo "Done. The first boot takes a few minutes. Then go through the welcome wizard."
