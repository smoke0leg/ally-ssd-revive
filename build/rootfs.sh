#!/usr/bin/env bash
# Build the Debian 13 live system for the ally-ssd-revive image and collect the signed boot chain.
# Runs as root inside a privileged debian:trixie container (started by build/build-image.sh):
#
#   build/rootfs.sh <source dir> <output dir> <uid:gid to own the output>
#
# Output:
#   live/vmlinuz live/initrd.img live/filesystem.squashfs   kernel (Debian-signed), initramfs, root fs
#   efi/bootx64.efi efi/mmx64.efi efi/grubx64.efi           shim (Microsoft-signed), MokManager,
#                                                             GRUB for removable media (Debian-signed)
#   packages.txt  signatures.txt  grub-embedded.txt          what went in, for BUILDINFO / review
set -euo pipefail
SRC=${1:?source dir}; OUT=${2:?output dir}; OWNER=${3:-0:0}
SUITE=trixie
MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}
SECMIRROR=${DEBIAN_SECURITY_MIRROR:-http://security.debian.org/debian-security}
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
log() { echo "==> [rootfs] $*"; }

# Everything the toolkit scripts call, from usb/ (checked inside the finished root fs).
NEED_CMDS="bash python3 nvme smartctl ddrescue sgdisk efibootmgr mokutil dmidecode lspci openssl
 setfont setterm blkid lsblk findmnt mountpoint blockdev losetup mount umount udevadm systemctl
 modprobe lsmod pkill md5sum sha256sum od paste stat truncate find awk sed grep timeout dd cmp
 tee sort ntfs-3g agetty"

PACKAGES="systemd-sysv udev dbus kmod procps util-linux util-linux-extra bsdextrautils mount
 initramfs-tools zstd live-boot gawk findutils diffutils less
 python3 nvme-cli smartmontools gddrescue gdisk efibootmgr mokutil dmidecode pciutils usbutils
 openssl kbd console-setup-linux ntfs-3g exfatprogs dosfstools"

log "host tools"
apt-get update -qq
apt-get install -y -qq --no-install-recommends mmdebstrap squashfs-tools sbsigntool binutils ca-certificates >/dev/null

mkdir -p "$OUT"; find "$OUT" -mindepth 1 -delete      # $OUT is a bind mount: empty it, keep it
mkdir -p "$OUT/live" "$OUT/efi"
ROOT=/tmp/ally-rootfs
rm -rf "$ROOT"

log "mmdebstrap $SUITE (+ kernel and AMD firmware from $SUITE-backports)"
# shellcheck disable=SC2016  # the hooks are expanded by mmdebstrap, with $1 = the root fs
mmdebstrap --mode=root --variant=minbase --components=main,non-free-firmware \
    --include="$(echo "$PACKAGES" | tr -s ' \n' ',' | sed 's/^,//; s/,$//')" \
    --aptopt='Acquire::Retries "3"' \
    --dpkgopt='path-exclude=/usr/share/man/*' \
    --dpkgopt='path-exclude=/usr/share/info/*' \
    --dpkgopt='path-exclude=/usr/share/locale/*' \
    --dpkgopt='path-include=/usr/share/locale/locale.alias' \
    --dpkgopt='path-exclude=/usr/share/doc/*' \
    --dpkgopt='path-include=/usr/share/doc/*/copyright' \
    --customize-hook="cp -a '$SRC/build/rootfs-overlay/.' \"\$1\"/" \
    --customize-hook='chmod 755 "$1"/etc/initramfs-tools/hooks/zz-ally-no-nvme' \
    --customize-hook='chroot "$1" apt-get install -y -q --no-install-recommends -t '"$SUITE"'-backports linux-image-amd64 firmware-amd-graphics' \
    --customize-hook='chroot "$1" systemctl enable ally-ssd.service' \
    --customize-hook='chroot "$1" systemctl mask fstrim.timer e2scrub_all.timer e2scrub_reap.service apt-daily.timer apt-daily-upgrade.timer systemd-timesyncd.service' \
    --customize-hook='rm -rf "$1"/var/lib/apt/lists/* "$1"/var/cache/apt/*' \
    "$SUITE" "$ROOT" \
    "deb $MIRROR $SUITE main non-free-firmware" \
    "deb $MIRROR $SUITE-updates main non-free-firmware" \
    "deb $MIRROR $SUITE-backports main non-free-firmware" \
    "deb $SECMIRROR $SUITE-security main non-free-firmware"

log "checks"
missing=""
for c in $NEED_CMDS; do chroot "$ROOT" sh -c "command -v $c" >/dev/null || missing="$missing $c"; done
[ -z "$missing" ] || { echo "missing commands in the root fs:$missing" >&2; exit 1; }
KVER=$(find "$ROOT/boot" -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -n 1)
[ -n "$KVER" ] || { echo "no kernel installed" >&2; exit 1; }
log "kernel $KVER"
chroot "$ROOT" lsinitramfs "/boot/initrd.img-$KVER" > /tmp/initrd.list
grep -q 'scripts/live' /tmp/initrd.list || { echo "live-boot missing from the initramfs" >&2; exit 1; }
if grep -E 'kernel/drivers/nvme/.*\.ko' /tmp/initrd.list; then echo "NVMe driver is in the initramfs" >&2; exit 1; fi
grep -qE 'kernel/drivers/usb/storage/usb-storage\.ko' /tmp/initrd.list || { echo "usb-storage missing from the initramfs" >&2; exit 1; }
grep -qE 'kernel/fs/fat/vfat\.ko' /tmp/initrd.list || { echo "vfat missing from the initramfs" >&2; exit 1; }
echo "initramfs: $(wc -l < /tmp/initrd.list) files, live-boot yes, usb-storage yes, vfat yes, nvme no"

cp "$ROOT/boot/vmlinuz-$KVER" "$OUT/live/vmlinuz"
cp "$ROOT/boot/initrd.img-$KVER" "$OUT/live/initrd.img"
dpkg-query --admindir="$ROOT/var/lib/dpkg" -W -f '${Package} ${Version}\n' > "$OUT/packages.txt"
rm -f "$ROOT"/boot/vmlinuz-* "$ROOT"/boot/initrd.img-* "$ROOT"/vmlinuz* "$ROOT"/initrd.img*

log "squashfs"
mksquashfs "$ROOT" "$OUT/live/filesystem.squashfs" -noappend -comp xz -Xbcj x86 -b 1M -quiet -no-progress
rm -rf "$ROOT"

log "signed boot chain"
mkdir -p /tmp/sb && cd /tmp/sb
apt-get download -qq shim-signed shim-helpers-amd64-signed grub-efi-amd64-signed
for d in ./*.deb; do dpkg-deb -x "$d" x; done
find x -name '*.efi.signed*' | sort
cp x/usr/lib/shim/shimx64.efi.signed "$OUT/efi/bootx64.efi"
cp x/usr/lib/shim/mmx64.efi.signed "$OUT/efi/mmx64.efi"
cp x/usr/lib/grub/x86_64-efi-signed/gcdx64.efi.signed "$OUT/efi/grubx64.efi"
{
    for f in efi/bootx64.efi efi/mmx64.efi efi/grubx64.efi live/vmlinuz; do
        echo "== $f"; sbverify --list "$OUT/$f"
    done
} > "$OUT/signatures.txt" 2>&1
cat "$OUT/signatures.txt"
sig() { awk -v f="== $1" '$0 == f {on = 1; next} /^== / {on = 0} on' "$OUT/signatures.txt"; }
sig efi/bootx64.efi | grep -q 'Microsoft Corporation UEFI CA' || { echo "shim is not Microsoft-signed" >&2; exit 1; }
for f in efi/grubx64.efi live/vmlinuz; do
    sig "$f" | grep -q 'Debian Secure Boot' || { echo "$f is not Debian-signed" >&2; exit 1; }
done
# how the signed GRUB finds its configuration (printed for review; grub.cfg is placed to match)
strings -n 3 "$OUT/efi/grubx64.efi" | grep -B2 -A16 -m1 'disk/info' > "$OUT/grub-embedded.txt" || true
cat "$OUT/grub-embedded.txt"

chown -R "$OWNER" "$OUT"
ls -la "$OUT" "$OUT/live" "$OUT/efi"
log "done"
