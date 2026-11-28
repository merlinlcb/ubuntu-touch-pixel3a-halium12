# Ubuntu Touch 24.04 for the Pixel 3a (sargo) — Halium 12, with working VoLTE

A fork of the UBports [Halium 12 community port for the Pixel 3a](https://gitlab.com/ubports/porting/community-ports/android12/google-pixel-3a/google-sargo)
with the fixes needed to use it as a daily phone, most importantly **VoLTE calls**. Carriers that have
shut down 2G/3G (like T-Mobile US) need VoLTE for any call at all, and the stable Halium 9 build of
Ubuntu Touch for this phone has no VoLTE.

Only the **Pixel 3a (sargo)** is supported. The 3a XL (bonito) shares the kernel but is untested.

## Status

Tested on a Pixel 3a on T-Mobile US. Every fix below runs on that phone, which was set up step by
step; the release images are built from this repo with all of them included, but **that exact image
has not been flashed yet**. If you try it, please report back in Issues.

| Feature | Status |
|---|---|
| VoLTE calls, outgoing and incoming (audio both ways, hang up) | Works |
| SMS, MMS (receive and send, including photos) | Works |
| Mobile data, Wi-Fi | Works |
| Bluetooth audio; headsets offer the Handsfree (call) profile | Works; call audio over Bluetooth not fully confirmed |
| Fingerprint sensor | Sensor service starts; enrolment not fully confirmed |
| Camera, sensors, Waydroid (Android apps) | Work |
| 5G | No (the modem has none) |
| VoLTE registration after boot | Usually seconds; occasionally takes a few minutes. Calls placed before it registers don't connect |

## Install

You need: an unlocked bootloader (Developer options → OEM unlocking, then `fastboot flashing unlock`),
`adb`/`fastboot` on your computer, and Google's **Android 12.1 factory image for sargo, SP2A.220505.008**
(`sargo-sp2a.220505.008-factory-071e368a.zip` from
[developers.google.com/android/images](https://developers.google.com/android/images#sargo)).
The port uses that release's firmware and vendor partition, so the version must match.

**This wipes the phone.**

1. Download `boot.img`, `dtbo.img` and `system.img.xz` from [Releases](../../releases) and unpack
   `system.img.xz` (`unxz system.img.xz`). Check them against `SHA256SUMS`.
2. Unzip the factory image.
3. Put the phone in fastboot mode (hold power + volume down) and connect it.
4. Run:

   ```sh
   ./flash.sh path/to/sargo-sp2a.220505.008 path/to/release-images
   ```

   This flashes stock Android 12.1 to slot a, then Ubuntu Touch over it: it removes the `product_a`
   and `system_ext_a` logical partitions (to make room), flashes `system_a`, `boot_a`, `dtbo_a`,
   disables verified boot and formats userdata. Run `./flash.sh ... stock` and `./flash.sh ... ut`
   to do the two halves separately.

The first boot takes a few minutes. Then go through the welcome wizard.

To return to Android, flash the factory image again with its own `flash-all.sh`.

## What this fork changes

Compared with the upstream port:

| Problem | Fix |
|---|---|
| Calls stuck at "dialing" | `overlay/.../ofono/binder.conf`: `radioInterface = 1.3` (the vendor radio is IRadio 1.3) |
| VoLTE calls crash the modem's IMS service (qcrild SIGSEGV) at call start and call end | `fixes/ofono-binder-plugin-ext-qti/`: the QTI IMS plugin advertises its full HIDL callback chain and registers `IRadioExtIndication`. Built against newer UBports 24.04-2.x telephony libraries (`extra-debs/`) |
| oFono binds the old IMS interface if it starts before the vendor IMS service | `rootfs-additions/.../ofono.service.d/10-wait-for-ims-radio.conf` |
| Network stays on "searching" | The radio preference defaulted to 5G, which this phone lacks: `sargo-lte-preference.service` switches it to LTE |
| Android container never starts (frozen Google logo) | Vendor is a logical partition on Android 12; the container's partition guess picked the physical, busy one. `rootfs-additions/.../var/lib/lxc/android/vendor.img` points at `/dev/mapper/vendor_a` |
| Attaching photos to MMS (any app-to-app file transfer) fails | `fixes/kernel/0001`: AppArmor answered profile queries with uid 0, so `owner` rules never matched |
| Bluetooth headsets can't be used for calls | `fixes/kernel/0002`: enable `CONFIG_BT_RFCOMM` |
| No fingerprint sensor | Android 12 runs keystore2 to make the Keymaster TEE and StrongBox agree on an HMAC key; Halium has no keystore2, so the fingerprint TA can't get its auth-token key. `fixes/km-hmac-share/` does that agreement at boot |
| Container builds boot to a dead initramfs | `deviceinfo_prebuilt_boot_ramdisk` doesn't resolve inside the build container; `build-sargo.sh` copies the port's ramdisk into place |

## Build

Needs podman (or docker) that can run arm64 containers (qemu-user-static), git, and about 30 GB free.

```sh
./build-sargo.sh      # writes images/boot.img, images/dtbo.img, images/system.img
```

`build-extras.sh` builds the arm64 pieces (patched QTI plugin, `km-hmac-share`) and stages them with
`extra-debs/` in `rootfs-additions-built/`; `build-sargo.sh` then clones the kernel, applies
`fixes/kernel/*.patch`, runs the port's normal build in Ubuntu 22.04 (as its CI does) and adds
`rootfs-additions/` and `rootfs-additions-built/` to the system image as real files. (The port's
`overlay/` ends up in `/opt/halium-overlay`, which can only bind-mount over files that already
exist, so new files and newer libraries can't go there.)

## Credits and licenses

The port, its overlay and build setup are from the UBports community (Apache-2.0, see `LICENSE` and
`README.upstream.md`). Kernel patches are GPL-2.0 like the kernel. The QTI plugin patches follow the
plugin's license. `extra-debs/` are unmodified UBports packages from `repo.ubports.com` (24.04-2.x).
