#!/usr/bin/env bash
# Builds the arm64 pieces this port adds on top of the UBports rootfs and stages them in
# 24.04-1.x-overlay/ (copied over the system image by build/build-tarball-mainline.sh):
#   - ofono-binder-plugin-ext-qti with fixes/ofono-binder-plugin-ext-qti/*.patch (VoLTE call crash fix)
#   - km-hmac-share (Keymaster HMAC agreement, needed for the fingerprint sensor)
#   - the newer UBports 24.04-2.x telephony packages in extra-debs/
# Needs podman (or docker) able to run arm64 containers (qemu-user-static / binfmt).
set -euo pipefail
cd "$(dirname "$0")"
QTI_REPO=https://gitlab.com/ubports/development/core/hybris-support/ofono-binder-plugin-ext-qti.git
QTI_BASE=71b9d41      # upstream main the patches apply to
ENGINE="$(command -v podman || command -v docker)"
rm -rf extras-out rootfs-additions-built 24.04-1.x-overlay
mkdir -p extras-out
"$ENGINE" run --rm --arch arm64 -v "$PWD:/src:Z" -w /src docker.io/library/ubuntu:24.04 bash -c "
set -e; export DEBIAN_FRONTEND=noninteractive
apt-get update -qq; apt-get install -y -qq --no-install-recommends ca-certificates curl gnupg git >/dev/null
curl -fsSL https://repo.ubports.com/keyring.gpg -o /usr/share/keyrings/ubports.gpg
echo 'deb [signed-by=/usr/share/keyrings/ubports.gpg] https://repo.ubports.com/ 24.04-2.x main' > /etc/apt/sources.list.d/ubports.list
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential debhelper devscripts pkg-config libglib2.0-dev \
  libglibutil-dev libgbinder-dev libgbinder-radio1-dev ofono-sailfish-dev libofonobinderpluginext-dev >/dev/null
# patched QTI IMS plugin
git clone -q $QTI_REPO /tmp/qti && cd /tmp/qti && git checkout -q $QTI_BASE
git -c user.name=build -c user.email=build@localhost am -q /src/fixes/ofono-binder-plugin-ext-qti/*.patch
DEBEMAIL=build@localhost DEBFULLNAME=build dch -l +sargo 'VoLTE call fixes for the Pixel 3a (sargo) Halium 12 port' -D noble >/dev/null 2>&1
dpkg-buildpackage -b -us -uc >/dev/null 2>&1
cp /tmp/ofono-binder-plugin-ext-qti_*_arm64.deb /src/extras-out/
# km-hmac-share
gcc -O2 -Wall -o /src/extras-out/km-hmac-share /src/fixes/km-hmac-share/km-hmac-share.c \$(pkg-config --cflags --libs libgbinder glib-2.0)
# stage everything as files over the rootfs
O=/src/rootfs-additions-built/system
mkdir -p \$O/usr/local/bin
for deb in /src/extra-debs/*.deb /src/extras-out/*.deb; do dpkg-deb -x \$deb \$O; done
install -m 755 /src/extras-out/km-hmac-share \$O/usr/local/bin/km-hmac-share
"
echo "Staged in rootfs-additions-built/system:"; find rootfs-additions-built/system -type f | sort
