#!/usr/bin/env bash
# Build the ally-ssd-revive USB disk image from the official SystemRescue ISO.
#
#   build/build-image.sh [version]      -> dist/ally-ssd-revive-<version>.img
#
# Image layout (MBR, works with Rufus / balenaEtcher / dd):
#   p1  FAT32  label = SystemRescue's archisolabel   SystemRescue + toolkit (ally-ssd/, autorun/)
#   p2  FAT32  label = ALLYLOGS                        ally-ssd.conf + logs written by the toolkit
#
# Needs: curl sha256sum xorriso mkfs.fat (dosfstools) mtools sfdisk (fdisk). No root required.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(printf '%s' "${1:-dev}" | tr -c 'A-Za-z0-9._-' '-')
SR_VER=13.03
ISO_NAME="systemrescue-${SR_VER}-amd64.iso"
ISO_URL="https://fastly-cdn.system-rescue.org/releases/${SR_VER}/${ISO_NAME}"
ISO_SHA256=b71b98ba6b92145524cb1a72206b9888a59861ad6fb05d127faf618ca0136891
NVME_PARAMS="nvme_core.default_ps_max_latency_us=0 nvme_core.io_timeout=255 pcie_aspm.policy=performance"
KPARAMS="consoleblank=0 $NVME_PARAMS"      # no console blanking during multi-hour runs
LOG_MIB=256
CACHE=${CACHE:-cache}
WORK=${WORK:-work}
DIST=${DIST:-dist}
export MTOOLS_SKIP_CHECK=1

need() { command -v "$1" >/dev/null || { echo "missing tool: $1" >&2; exit 1; }; }
for t in curl sha256sum xorriso mkfs.fat mcopy mdir sfdisk; do need "$t"; done
log() { echo "==> $*"; }

mkdir -p "$CACHE" "$DIST"
rm -rf "$WORK"; mkdir -p "$WORK"

# ---------- 1. official SystemRescue ISO, pinned by SHA-256 ----------
ISO="$CACHE/$ISO_NAME"
if ! echo "$ISO_SHA256  $ISO" | sha256sum -c --status 2>/dev/null; then
    log "downloading $ISO_URL"
    curl -fL --retry 3 --retry-delay 5 -o "$ISO.part" "$ISO_URL"
    mv "$ISO.part" "$ISO"
fi
echo "$ISO_SHA256  $ISO" | sha256sum -c -

# ---------- 2. extract ----------
log "extracting ISO"
xorriso -osirrox on -indev "$ISO" -extract / "$WORK/root" >/dev/null 2>&1
chmod -R u+w "$WORK/root"
GRUBCFG="$WORK/root/boot/grub/grubsrcd.cfg"
LABEL=$(grep -oE 'archisolabel=[A-Z0-9_]+' "$GRUBCFG" | head -n 1 | cut -d= -f2)
[ -n "$LABEL" ] || { echo "cannot find archisolabel in grubsrcd.cfg" >&2; exit 1; }
log "SystemRescue $SR_VER, boot label $LABEL"

# ---------- 3. toolkit ----------
mkdir -p "$WORK/root/autorun" "$WORK/root/ally-ssd"
cp usb/autorun/autorun "$WORK/root/autorun/autorun"
cp usb/ally-ssd/*.sh usb/ally-ssd/menu.py usb/ally-ssd/ally-ssd.conf "$WORK/root/ally-ssd/"
sed -i "s/@VERSION@/$VERSION/" "$WORK/root/ally-ssd/common.sh"
grep -q "TOOLKIT_VERSION=\"$VERSION\"" "$WORK/root/ally-ssd/common.sh"

# ---------- 4. boot menu ----------
# default entry: renamed, NVMe power-saving off, long I/O timeout; menu timeout 30 s -> 5 s
awk -v p="$KPARAMS" '
    /^\tset timeout=[0-9]+$/ && !t { sub(/=[0-9]+/, "=5"); t = 1 }
    $0 == "menuentry \047Boot SystemRescue using default options\047 {" {
        $0 = "menuentry \047Ally SSD Revive - start (mode from ally-ssd.conf, default: read-only diagnostics)\047 {"; m = 1
    }
    m && /^\tlinux / { $0 = $0 " " p; m = 0; d = 1 }
    { print }
    END { if (!t || !d) exit 1 }
' "$GRUBCFG" > "$GRUBCFG.new" || { echo "grubsrcd.cfg layout changed - patch failed" >&2; exit 1; }
mv "$GRUBCFG.new" "$GRUBCFG"
grep -q "iomem=relaxed $KPARAMS\$" "$GRUBCFG"

# extra entries, sourced by grubsrcd.cfg from custom.cfg
INITRD="/sysresccd/boot/intel_ucode.img /sysresccd/boot/amd_ucode.img /sysresccd/boot/x86_64/sysresccd.img"
cat > "$WORK/root/boot/grub/custom.cfg" <<EOF
# ally-ssd-revive boot menu entries

menuentry 'Ally SSD Revive - read-only diagnostics only (ignores ally-ssd.conf)' {
	set gfxpayload=keep
	linux /sysresccd/boot/x86_64/vmlinuz archisobasedir=sysresccd \$archiso_param iomem=relaxed $KPARAMS allyssd.mode=diag
	initrd $INITRD
}

menuentry 'Ally SSD Revive - button test (1 min, writes nothing to any SSD)' {
	set gfxpayload=keep
	linux /sysresccd/boot/x86_64/vmlinuz archisobasedir=sysresccd \$archiso_param iomem=relaxed consoleblank=0 allyssd.mode=inputtest
	initrd $INITRD
}

menuentry 'Ally SSD Revive - toolkit off (plain SystemRescue shell)' {
	set gfxpayload=keep
	linux /sysresccd/boot/x86_64/vmlinuz archisobasedir=sysresccd \$archiso_param iomem=relaxed allyssd.mode=off
	initrd $INITRD
}
EOF

# ---------- 5. filesystems ----------
ROOT_MIB=$(du -sm --apparent-size "$WORK/root" | cut -f1)
P1_MIB=$(( ROOT_MIB * 105 / 100 + 64 ))
P1_START=2048
P1_SECT=$(( P1_MIB * 2048 ))
P2_START=$(( P1_START + P1_SECT ))
P2_SECT=$(( LOG_MIB * 2048 ))
TOTAL_SECT=$(( P2_START + P2_SECT ))

log "p1 ${P1_MIB} MiB (content ${ROOT_MIB} MiB), p2 ${LOG_MIB} MiB"
truncate -s "${P1_MIB}M" "$WORK/p1.img"
mkfs.fat -F 32 -n "$LABEL" -i 41534231 -h "$P1_START" "$WORK/p1.img" >/dev/null
mcopy -s -m -Q -i "$WORK/p1.img" "$WORK/root"/* ::/

truncate -s "${LOG_MIB}M" "$WORK/p2.img"
mkfs.fat -F 32 -n ALLYLOGS -i 41534232 -h "$P2_START" "$WORK/p2.img" >/dev/null
mcopy -Q -i "$WORK/p2.img" usb/ally-ssd/ally-ssd.conf ::/ally-ssd.conf
mcopy -Q -i "$WORK/p2.img" usb/logs/README.txt ::/README.txt

# ---------- 6. disk image ----------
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

# ---------- 7. self-check ----------
mdir -i "$IMG@@$(( P1_START * 512 ))" ::/ally-ssd >/dev/null
mdir -i "$IMG@@$(( P1_START * 512 ))" ::/ally-ssd/menu.py >/dev/null
mdir -i "$IMG@@$(( P1_START * 512 ))" ::/EFI/boot/bootx64.efi >/dev/null
mdir -i "$IMG@@$(( P2_START * 512 ))" ::/ally-ssd.conf >/dev/null
sfdisk -l "$IMG"

cat > "$DIST/BUILDINFO.txt" <<EOF
ally-ssd-revive $VERSION
commit:        ${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}
base:          SystemRescue $SR_VER ($ISO_NAME)
base sha256:   $ISO_SHA256
base source:   $ISO_URL
changes:       added /ally-ssd/ and /autorun/autorun, edited /boot/grub/grubsrcd.cfg (default entry,
               timeout 5 s, kernel params: $KPARAMS), replaced /boot/grub/custom.cfg,
               added partition 2 (FAT32 ALLYLOGS)
EOF
rm -rf "$WORK"
log "done: $IMG"
