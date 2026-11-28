#!/usr/bin/env bash
# Builds the whole port: arm64 extras, then kernel (with fixes/kernel/*.patch), boot.img, dtbo.img
# and the Ubuntu Touch system.img (with rootfs-additions/), inside Ubuntu 22.04 like the port's
# CI. Output: images/
set -euo pipefail
cd "$(dirname "$0")"
ENGINE="$(command -v podman || command -v docker)"
./build-extras.sh

# Kernel: clone it the way build/setup_repositories.sh would, then apply our patches
. ./deviceinfo
K="workdir/downloads/$(basename "$deviceinfo_kernel_source" .git)"
mkdir -p workdir/downloads
if [ ! -d "$K" ]; then
    git clone -q --depth 1 --recursive -b "$deviceinfo_kernel_source_branch" "$deviceinfo_kernel_source" "$K"
fi
for p in fixes/kernel/*.patch; do
    if git -C "$K" apply --check "$PWD/$p" 2>/dev/null; then git -C "$K" apply "$PWD/$p"; echo "applied $p"
    else git -C "$K" apply --reverse --check "$PWD/$p" && echo "already applied: $p"; fi
done
# deviceinfo_prebuilt_boot_ramdisk (../../halium-boot-ramdisk.img) does not resolve in a container
# build, which silently falls back to a generic ramdisk that can't map the dynamic partitions.
cp halium-boot-ramdisk.img workdir/downloads/halium-boot-ramdisk.img

"$ENGINE" run --rm -v "$PWD:/src:Z" -w /src docker.io/library/ubuntu:22.04 bash -c '
set -xe
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends bc bison build-essential ca-certificates cpio curl \
  fakeroot flex git kmod libelf-dev libssl-dev libtinfo5 lz4 python2 python3 sudo unzip wget \
  xz-utils pahole libbpf-dev img2simg jq zstd e2fsprogs android-sdk-libsparse-utils device-tree-compiler android-tools-mkbootimg
ln -sf python2 /usr/bin/python
wget -q https://raw.githubusercontent.com/LineageOS/android_system_tools_mkbootimg/lineage-19.1/mkbootimg.py -O /usr/bin/mkbootimg && chmod +x /usr/bin/mkbootimg
[ -d build ] || git clone -q https://gitlab.com/ubports/porting/community-ports/halium-generic-adaptation-build-tools.git build
./build/build.sh -b workdir
# The port keeps its overlay in /opt/halium-overlay, which can only bind-mount over files that
# already exist and is applied after the Android partitions are mounted. New files (services,
# km-hmac-share, newer telephony libraries, the vendor link) must be real rootfs files: add
# rootfs-additions/ and rootfs-additions-built/ to the device tarball'"'"'s system/ root.
rm -rf /tmp/dev && mkdir /tmp/dev && tar -xJf out/device_sargo.tar.xz -C /tmp/dev
cp -a rootfs-additions/system/. /tmp/dev/system/
cp -a rootfs-additions-built/system/. /tmp/dev/system/
tar -cJf out/device_sargo.tar.xz -C /tmp/dev --owner=root --group=root partitions/ system/
./build/prepare-fake-ota.sh out/device_sargo.tar.xz ota
mkdir -p images
./build/system-image-from-ota.sh ota/ubuntu_command images
cp workdir/tmp/partitions/boot.img workdir/tmp/partitions/dtbo.img images/ 2>/dev/null || cp out/boot.img out/dtbo.img images/
ls -la images
'
