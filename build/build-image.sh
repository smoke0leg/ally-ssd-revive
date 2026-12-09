#!/usr/bin/env bash
# Build the ally-ssd-revive USB disk image: a small Debian 13 live system plus the toolkit.
# The boot chain is signed (shim by Microsoft, GRUB and the kernel by Debian), so the stick
# boots with Secure Boot ON as well as OFF.
#
#   build/build-image.sh [version]      -> dist/ally-ssd-revive-<version>.img
#
# Image layout (MBR, works with Rufus / balenaEtcher / dd):
#   p1  FAT32  ALLYBOOT   EFI/boot (shim, GRUB), boot/grub/grub.cfg, live/ (kernel, initramfs,
#                         root fs), toolkit (ally-ssd/, autorun/)
#   p2  FAT32  ALLYLOGS   ally-ssd.conf + logs written by the toolkit
#
# Needs: docker (the root fs is built in a privileged debian:trixie container, see build/rootfs.sh),
# mkfs.fat (dosfstools), mtools, sfdisk (fdisk). ROOTFS_OUT=<dir> reuses an earlier rootfs.sh output.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(printf '%s' "${1:-dev}" | tr -c 'A-Za-z0-9._-' '-')
BOOT_LABEL=ALLYBOOT
DEBIAN_IMAGE=${DEBIAN_IMAGE:-debian:trixie}
NVME_PARAMS="nvme_core.default_ps_max_latency_us=0 nvme_core.io_timeout=255 pcie_aspm.policy=performance"
KPARAMS="consoleblank=0 $NVME_PARAMS"      # no console blanking during multi-hour runs
BASE_PARAMS="boot=live quiet loglevel=3 systemd.gpt_auto=0 systemd.firstboot=off"
LOG_MIB=256
WORK=${WORK:-work}
DIST=${DIST:-dist}
export MTOOLS_SKIP_CHECK=1

need() { command -v "$1" >/dev/null || { echo "missing tool: $1" >&2; exit 1; }; }
for t in mkfs.fat mcopy mdir sfdisk; do need "$t"; done
log() { echo "==> $*"; }

mkdir -p "$DIST"
rm -rf "$WORK"; mkdir -p "$WORK/root"

# ---------- 1. Debian live root fs + signed boot chain ----------
RF=${ROOTFS_OUT:-$WORK/rootfs}
if [ -z "${ROOTFS_OUT:-}" ]; then
    need docker
    log "building the Debian root fs in $DEBIAN_IMAGE"
    mkdir -p "$RF"
    docker run --rm --privileged -v "$PWD:/src:ro" -v "$(cd "$RF" && pwd):/out" "$DEBIAN_IMAGE" \
        bash /src/build/rootfs.sh /src /out "$(id -u):$(id -g)"
fi
for f in live/vmlinuz live/initrd.img live/filesystem.squashfs efi/bootx64.efi efi/mmx64.efi efi/grubx64.efi packages.txt; do
    [ -s "$RF/$f" ] || { echo "root fs output missing: $RF/$f" >&2; exit 1; }
done
KERNEL=$(grep -E '^linux-image-[0-9]' "$RF/packages.txt" | head -n 1)

# ---------- 2. boot partition content ----------
R="$WORK/root"
mkdir -p "$R/EFI/boot" "$R/boot/grub" "$R/live" "$R/.disk" "$R/autorun" "$R/ally-ssd"
cp "$RF/efi/bootx64.efi" "$RF/efi/mmx64.efi" "$RF/efi/grubx64.efi" "$R/EFI/boot/"
cp "$RF/live/vmlinuz" "$RF/live/initrd.img" "$RF/live/filesystem.squashfs" "$R/live/"
cp "$RF/packages.txt" "$R/live/packages.txt"
echo "ally-ssd-revive $VERSION (Debian 13 live)" > "$R/.disk/info"     # the signed GRUB looks for this file

cp usb/autorun/autorun "$R/autorun/autorun"
cp usb/ally-ssd/*.sh usb/ally-ssd/menu.py usb/ally-ssd/ally-ssd.conf "$R/ally-ssd/"
sed -i "s/@VERSION@/$VERSION/" "$R/ally-ssd/common.sh"
grep -q "TOOLKIT_VERSION=\"$VERSION\"" "$R/ally-ssd/common.sh"

# ---------- 3. boot menu ----------
# The test suite rewrites the allyssd_extra line (serial console, short pauses).
cat > "$R/boot/grub/grub.cfg" <<EOF
# ally-ssd-revive $VERSION boot menu
# shim (Microsoft-signed) -> GRUB (Debian-signed) -> kernel (Debian-signed): works with Secure Boot on.
set timeout=5
set default=0
set allyssd_base="$BASE_PARAMS"
set allyssd_nvme="$KPARAMS"
set allyssd_extra=""

menuentry 'Ally SSD Revive - start (mode from ally-ssd.conf, default: read-only diagnostics)' {
	linux /live/vmlinuz \$allyssd_base \$allyssd_nvme \$allyssd_extra
	initrd /live/initrd.img
}

menuentry 'Ally SSD Revive - read-only diagnostics only (ignores ally-ssd.conf)' {
	linux /live/vmlinuz \$allyssd_base \$allyssd_nvme allyssd.mode=diag \$allyssd_extra
	initrd /live/initrd.img
}

menuentry 'Ally SSD Revive - button test (1 min, writes nothing to any SSD)' {
	linux /live/vmlinuz \$allyssd_base consoleblank=0 allyssd.mode=inputtest \$allyssd_extra
	initrd /live/initrd.img
}

menuentry 'Ally SSD Revive - toolkit off (plain Linux shell)' {
	linux /live/vmlinuz \$allyssd_base allyssd.mode=off \$allyssd_extra
	initrd /live/initrd.img
}

menuentry 'UEFI firmware settings (BIOS)' {
	fwsetup
}
EOF
# in case the signed GRUB reads the config next to itself instead of /boot/grub
cat > "$R/EFI/boot/grub.cfg" <<'EOF'
search --no-floppy --file --set=root /.disk/info
set prefix=($root)/boot/grub
configfile $prefix/grub.cfg
EOF

# ---------- 4. filesystems ----------
ROOT_MIB=$(du -sm --apparent-size "$R" | cut -f1)
P1_MIB=$(( ROOT_MIB * 105 / 100 + 64 ))
P1_START=2048
P1_SECT=$(( P1_MIB * 2048 ))
P2_START=$(( P1_START + P1_SECT ))
P2_SECT=$(( LOG_MIB * 2048 ))
TOTAL_SECT=$(( P2_START + P2_SECT ))

log "p1 ${P1_MIB} MiB (content ${ROOT_MIB} MiB), p2 ${LOG_MIB} MiB"
truncate -s "${P1_MIB}M" "$WORK/p1.img"
mkfs.fat -F 32 -n "$BOOT_LABEL" -i 41534231 -h "$P1_START" "$WORK/p1.img" >/dev/null
( shopt -s dotglob; mcopy -s -m -Q -i "$WORK/p1.img" "$R"/* ::/ )

truncate -s "${LOG_MIB}M" "$WORK/p2.img"
mkfs.fat -F 32 -n ALLYLOGS -i 41534232 -h "$P2_START" "$WORK/p2.img" >/dev/null
mcopy -Q -i "$WORK/p2.img" usb/ally-ssd/ally-ssd.conf ::/ally-ssd.conf
mcopy -Q -i "$WORK/p2.img" usb/logs/README.txt ::/README.txt

# ---------- 5. disk image ----------
IMG="$DIST/ally-ssd-revive-$VERSION.img"
rm -f "$IMG"
truncate -s $(( TOTAL_SECT * 512 )) "$IMG"
sfdisk --no-reread --no-tell-kernel -q "$IMG" <<EOF
label: dos
label-id: 0x41534231
start=$P1_START, size=$P1_SECT, type=c, bootable
start=$P2_START, size=$P2_SECT, type=c
EOF
dd if="$WORK/p1.img" of="$IMG" bs=1M seek=1 conv=notrunc,sparse status=none
dd if="$WORK/p2.img" of="$IMG" bs=1M seek=$(( 1 + P1_MIB )) conv=notrunc,sparse status=none

# ---------- 6. self-check ----------
for f in ally-ssd/menu.py autorun/autorun EFI/boot/bootx64.efi EFI/boot/grubx64.efi boot/grub/grub.cfg \
         .disk/info live/vmlinuz live/initrd.img live/filesystem.squashfs; do
    mdir -i "$IMG@@$(( P1_START * 512 ))" "::/$f" >/dev/null || { echo "missing in image: $f" >&2; exit 1; }
done
mdir -i "$IMG@@$(( P2_START * 512 ))" ::/ally-ssd.conf >/dev/null
sfdisk -l "$IMG"

cat > "$DIST/BUILDINFO.txt" <<EOF
ally-ssd-revive $VERSION
commit:        ${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
base:          Debian 13 (trixie) live, built with mmdebstrap (build/rootfs.sh) in $DEBIAN_IMAGE
kernel:        $KERNEL (trixie-backports, Debian-signed)
boot chain:    shim (Microsoft-signed) -> GRUB (Debian-signed, removable-media build) -> kernel
kernel params: $BASE_PARAMS $KPARAMS
packages:      $(wc -l < "$RF/packages.txt") Debian packages, listed in live/packages.txt on the stick;
               sources: https://snapshot.debian.org (by name and version)
EOF
cp "$RF/packages.txt" "$DIST/packages.txt"
[ -f "$RF/signatures.txt" ] && cp "$RF/signatures.txt" "$DIST/signatures.txt"
log "done: $IMG ($(( $(stat -c %s "$IMG") / 1048576 )) MiB)"
