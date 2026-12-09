#!/usr/bin/env bash
# End-to-end test of the built USB image in QEMU (UEFI/OVMF, KVM when available).
#
# The image boots as a USB stick next to two emulated NVMe drives:
#   nvme "DECOY0001"  enumerated FIRST, filled with random data - must never change
#   nvme "TESTSN01"   3 GiB target filled with random data, model "QEMU NVMe Ctrl"
# and, in some boots, a USB backup drive labelled ALLYBACKUP (exFAT).
#
# Scenarios (each is a full boot that must power off by itself):
#   A  MODE=diag, target reports READ-ONLY, 4 GiB ALLYBACKUP connected
#        -> summary + hint, ally-ssd.conf.revive for TESTSN01, target copied to ALLYBACKUP as a
#           valid disk.vhd (decoy not copied), REPORT_public.md without serials, NVMe untouched
#   B  ally-ssd.conf.revive renamed to ally-ssd.conf  -> aborted by MODEL_MATCH=MZVMA, nothing written
#   C  MODE=revive, TARGET_SN empty                   -> refused, nothing written
#   D  MODE=revive, unknown serial                    -> refused, nothing written
#   E  right serial + model, 1 GiB ALLYBACKUP         -> backup impossible, aborted BEFORE the erase
#   F  CRLF config, 4 GiB ALLYBACKUP from A           -> backup reused, stage 1 done
#   G  (same config, next boot)                       -> stage 2: write tests, VERDICT ALIVE, report
#   H  (same config, next boot)                       -> "already finished", nothing new
# After every boot the decoy drive is checked bit-for-bit.
#
#   test/e2e.sh dist/ally-ssd-revive-<version>.img
# Needs: qemu-system-x86_64 qemu-img OVMF mtools jq sfdisk mkfs.exfat python3, sudo (to mount exFAT)
set -euo pipefail
IMG=${1:?usage: test/e2e.sh <image>}
T=${T:-e2e}
TARGET_SN=TESTSN01
DECOY_SN=DECOY0001
TARGET_MASK='TE\*\*\*\*01'
PHASE=init
L=""
TGT_OPT=""     # extra -device nvme options for the target (e.g. a read-only critical warning)
BKP=""         # backup drive image to connect, if any
SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
export MTOOLS_SKIP_CHECK=1

rm -rf "$T"; mkdir -p "$T"
cp --sparse=always "$IMG" "$T/usb.img"
P1_OFF=$(sfdisk -J "$T/usb.img" | jq '.partitiontable.partitions[0].start * 512')
P2_OFF=$(sfdisk -J "$T/usb.img" | jq '.partitiontable.partitions[1].start * 512')
U1="$T/usb.img@@$P1_OFF"
U2="$T/usb.img@@$P2_OFF"

# serial console + short on-screen pauses for the test copy only
mcopy -i "$U1" ::/boot/grub/grubsrcd.cfg "$T/grub.cfg"
sed -i 's/pcie_aspm.policy=performance$/& console=tty0 console=ttyS0,115200n8 allyssd.fast=1/' "$T/grub.cfg"
grep -q 'allyssd.fast=1' "$T/grub.cfg"
mcopy -o -i "$U1" "$T/grub.cfg" ::/boot/grub/grubsrcd.cfg

head -c 3G /dev/urandom > "$T/target.img"
TARGET_SUM=$(sha256sum < "$T/target.img")
head -c 64M /dev/urandom > "$T/decoy.img"
DECOY_SUM=$(sha256sum < "$T/decoy.img")
truncate -s 4G "$T/backup.img";       mkfs.exfat -L ALLYBACKUP "$T/backup.img" >/dev/null
truncate -s 1G "$T/backup-small.img"; mkfs.exfat -L ALLYBACKUP "$T/backup-small.img" >/dev/null

pick() { local f; for f in "$@"; do [ -f "$f" ] && { echo "$f"; return 0; }; done; return 1; }
OVMF_CODE=$(pick /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd) || { echo "OVMF firmware not found"; exit 1; }
OVMF_VARS=$(pick /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd) || { echo "OVMF vars not found"; exit 1; }
if [ -w /dev/kvm ]; then ACCEL=(-machine "q35,accel=kvm" -cpu host); else ACCEL=(-machine "q35,accel=tcg" -cpu max); echo "WARNING: no KVM, using TCG (slow)"; fi

fail() {
    echo "FAIL: $*"
    echo "---- serial console (last 80 lines) ----"; tail -n 80 "$T/serial-$PHASE.log" 2>/dev/null | tr '\r' '\n' | tail -n 80 || true
    exit 1
}
setcfg() { printf '%s\n' "$@" > "$T/ally-ssd.conf"; mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf; }
getlogs() { rm -rf "$T/logs-$PHASE"; mkdir -p "$T/logs-$PHASE"; mcopy -s -n -i "$U2" "::/*" "$T/logs-$PHASE/"; L="$T/logs-$PHASE"; }
boot() { # boot <phase> <timeout_s>   (uses TGT_OPT and BKP)
    PHASE=$1
    local bk=()
    [ -n "$BKP" ] && bk=(-drive "if=none,id=bkp,format=raw,file=$BKP" -device "usb-storage,bus=xhci.0,drive=bkp")
    echo "==> [$PHASE] booting (timeout $2 s)${TGT_OPT:+ target$TGT_OPT}${BKP:+ backup=${BKP##*/}}"
    cp "$OVMF_VARS" "$T/vars.fd"
    local t0=$SECONDS
    timeout "$2" qemu-system-x86_64 "${ACCEL[@]}" -smp 4 -m 6144 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$T/vars.fd" \
        -device qemu-xhci,id=xhci \
        -drive if=none,id=usb,format=raw,file="$T/usb.img" \
        -device usb-storage,bus=xhci.0,drive=usb,bootindex=1 \
        "${bk[@]}" \
        -drive if=none,id=decoy,format=raw,file="$T/decoy.img" \
        -device nvme,serial=$DECOY_SN,drive=decoy \
        -drive if=none,id=target,format=raw,file="$T/target.img" \
        -device "nvme,serial=$TARGET_SN,drive=target$TGT_OPT" \
        -nic none -display none -no-reboot \
        -serial file:"$T/serial-$PHASE.log" || fail "VM did not power off by itself (rc=$?)"
    echo "    powered off after $(( SECONDS - t0 )) s"
    [ "$(sha256sum < "$T/decoy.img")" = "$DECOY_SUM" ] || fail "DECOY DRIVE WAS MODIFIED"
    echo "    decoy drive unchanged"
    getlogs
}
target_same() { [ "$(sha256sum < "$T/target.img")" = "$TARGET_SUM" ]; }
no_serials() { # no_serials <file>: public report exists, serials only in masked form
    [ -s "$1" ] || fail "missing $1"
    grep -q "$TARGET_SN\|$DECOY_SN" "$1" && fail "serial number in public report $1"
    grep -q "$TARGET_MASK" "$1" || fail "masked serial missing in $1"
    return 0
}

# ---------- A: diagnostics, read-only target, backup drive ----------
setcfg "MODE=diag"
TGT_OPT=",smart_critical_warning=8"; BKP="$T/backup.img"
boot A 1800
TGT_OPT=""; BKP=""
S="$L/diag_1/00_SUMMARY.txt"
[ -f "$S" ] || fail "no diag summary"
grep -q "sn=$TARGET_SN" "$S" || fail "target missing from diag summary"
grep -q "sn=$DECOY_SN" "$S"  || fail "decoy missing from diag summary"
grep -q "(sn $TARGET_SN) is in READ-ONLY mode" "$S" || fail "read-only hint missing"
grep -q "(sn $DECOY_SN) is in READ-ONLY" "$S" && fail "decoy reported read-only"
grep -q "Backup: complete: disk.vhd" "$S" || fail "backup not reported complete: $(grep 'Backup:' "$S")"
target_same || fail "diag wrote to the target"
grep -q ' ro=1' "$L/diag_1/00_progress.txt" || fail "NVMe not switched to read-only"
grep -q ' ro=0' "$L/diag_1/00_progress.txt" && fail "an NVMe stayed writable during diag"
echo "    $(grep -o 'console font .*' "$L/diag_1/00_progress.txt")"
R="$L/ally-ssd.conf.revive"
[ -f "$R" ] || fail "ally-ssd.conf.revive not written"
grep -qx 'MODE=revive' "$R" && grep -qx "TARGET_SN=$TARGET_SN" "$R" && grep -qx 'MODEL_MATCH=MZVMA' "$R" \
    || fail "bad ally-ssd.conf.revive: $(cat "$R")"
grep -q 'has not been tested' "$R" || fail "untested-model note missing"
no_serials "$L/diag_1/REPORT_public.md"
grep -q "$DECOY_SN\|DE\*\*\*\*\*01" "$L/diag_1/REPORT_public.md" || fail "decoy missing from report"

mkdir -p "$T/bk"
$SUDO mount -o loop,ro "$T/backup.img" "$T/bk"
D="$T/bk/ally-ssd-backup/QEMU_NVMe_Ctrl_$TARGET_SN"
ls -la "$D" || true
[ -f "$D/backup.done" ] && [ -f "$D/disk.vhd" ] && [ -f "$D/README.txt" ] || { $SUDO umount "$T/bk"; fail "backup files missing"; }
[ -e "$D/disk.img" ] && { $SUDO umount "$T/bk"; fail "disk.img left behind"; }
[ -e "$T/bk/ally-ssd-backup/QEMU_NVMe_Ctrl_$DECOY_SN" ] && { $SUDO umount "$T/bk"; fail "decoy (not read-only) was copied"; }
[ "$(stat -c %s "$D/disk.vhd")" = $(( (3 << 30) + 512 )) ] || { $SUDO umount "$T/bk"; fail "disk.vhd size $(stat -c %s "$D/disk.vhd")"; }
cmp -n $(( 3 << 30 )) "$D/disk.vhd" "$T/target.img" || { $SUDO umount "$T/bk"; fail "backup content differs from the target"; }
qemu-img info -f vpc "$D/disk.vhd"
[ "$(qemu-img info -f vpc --output=json "$D/disk.vhd" | jq '."virtual-size"')" = $(( 3 << 30 )) ] \
    || { $SUDO umount "$T/bk"; fail "qemu-img does not read disk.vhd as a 3 GiB VHD"; }
qemu-img compare -f vpc -F raw "$D/disk.vhd" "$T/target.img" || { $SUDO umount "$T/bk"; fail "VHD content differs"; }
qemu-img create -q -f vpc -o subformat=fixed,force_size=on "$T/ref.vhd" 3G
python3 - "$D/disk.vhd" "$T/ref.vhd" <<'EOF' || { $SUDO umount "$T/bk"; fail "VHD footer check"; }
import struct, sys
def foot(p):
    with open(p, 'rb') as f:
        f.seek(-512, 2)
        return f.read(512)
a, b = foot(sys.argv[1]), foot(sys.argv[2])
assert a[:8] == b'conectix', a[:8]
s = sum(a[:64]) + sum(a[68:])
assert struct.unpack('>I', a[64:68])[0] == (~s) & 0xffffffff, 'checksum'
# qemu-img with force_size writes the maximum CHS (65535/16/255); disk.vhd uses the VHD spec formula
# (identical for disks over 127 GB). Everything else must match qemu-img's own fixed VHD.
for lo, hi, name in ((8, 24, 'features/version/data offset'), (40, 56, 'sizes'), (60, 64, 'disk type')):
    assert a[lo:hi] == b[lo:hi], (name, a[lo:hi].hex(), b[lo:hi].hex())
def chs(size):
    t = min(size // 512, 65535 * 16 * 255)
    if t >= 65535 * 16 * 63:
        spt, hd = 255, 16; cth = t // spt
    else:
        spt = 17; cth = t // spt; hd = max(4, (cth + 1023) // 1024)
        if cth >= hd * 1024 or hd > 16:
            spt, hd = 31, 16; cth = t // spt
        if cth >= hd * 1024:
            spt, hd = 63, 16; cth = t // spt
    return cth // hd, hd, spt
geo = struct.unpack('>HBB', a[56:60])
assert geo == chs(struct.unpack('>Q', a[48:56])[0]), ('geometry', geo)
print('    VHD footer OK: matches qemu-img, checksum valid, geometry', geo)
EOF
$SUDO umount "$T/bk"
echo "    A ok"

# ---------- B: the generated config, renamed as a user would -> model guard ----------
mcopy -n -i "$U2" ::/ally-ssd.conf.revive "$T/revive.conf"
mdel -i "$U2" ::/ally-ssd.conf.revive ::/ally-ssd.conf
mcopy -i "$U2" "$T/revive.conf" ::/ally-ssd.conf
boot B 600
grep -q "ABORT: model 'QEMU NVMe Ctrl' does not contain MODEL_MATCH='MZVMA'" "$L/revive_1/00_progress.txt" || fail "model guard did not trigger"
[ -e "$L/revive_state" ] && fail "state written after abort"
target_same || fail "B wrote to the target"
echo "    B ok"

# ---------- C: revive without serial ----------
setcfg "MODE=revive" "TARGET_SN="
boot C 600
[ -e "$L/revive_state" ] && fail "state written without serial"
ls -d "$L"/revive_2 >/dev/null 2>&1 && fail "revive started without serial"
target_same || fail "C wrote to the target"
echo "    C ok"

# ---------- D: unknown serial ----------
setcfg "MODE=revive" "TARGET_SN=NOSUCHSN" "MODEL_MATCH=ANY"
boot D 600
[ -e "$L/revive_state" ] && fail "state written for unknown serial"
[ -f "$L/revive_2/00_SUMMARY.txt" ] && fail "revive ran for unknown serial"
target_same || fail "D wrote to the target"
echo "    D ok"

# ---------- E: backup drive too small -> nothing erased ----------
setcfg "MODE=revive" "TARGET_SN=$TARGET_SN" "MODEL_MATCH=QEMU"
BKP="$T/backup-small.img"
boot E 900
BKP=""
grep -q "ABORT: backup to ALLYBACKUP not complete: not enough space" "$L/revive_3/00_progress.txt" \
    || fail "small backup drive did not stop the revive: $(grep -i 'backup\|ABORT' "$L/revive_3/00_progress.txt")"
[ -e "$L/revive_state" ] && fail "state written after backup abort"
target_same || fail "E wrote to the target"
echo "    E ok"

# ---------- F: stage 1, backup from A reused ----------
printf 'MODE=revive\r\nTARGET_SN="%s"   # CRLF + quotes + comment, like Windows Notepad\r\nMODEL_MATCH=QEMU\r\n' "$TARGET_SN" > "$T/ally-ssd.conf"
mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf
TGT_OPT=",smart_critical_warning=8"; BKP="$T/backup.img"
boot F 1200
TGT_OPT=""; BKP=""
grep -q "backup: rc=0 already complete" "$L/revive_4/00_progress.txt" || fail "backup from A not reused"
grep -q "STAGE 1 done" "$L/revive_4/00_SUMMARY.txt" || fail "stage 1 did not finish"
[ "$(cat "$L/revive_state")" = "2 $TARGET_SN" ] || fail "bad state after stage 1: $(cat "$L/revive_state")"
no_serials "$L/revive_4/REPORT_public.md"
echo "    F ok"

# ---------- G: stage 2 ----------
boot G 2400
grep -q "^VERDICT: ALIVE: full 3 GB write+verify passed with HMB off" "$L/revive_5/00_SUMMARY.txt" \
    || fail "stage 2 verdict: $(grep VERDICT "$L/revive_5/00_SUMMARY.txt" 2>/dev/null)"
grep -q "full write/verify: PASS" "$L/revive_5/00_SUMMARY.txt" || fail "full verify missing"
[ "$(cat "$L/revive_state")" = "done $TARGET_SN" ] || fail "bad state after stage 2"
target_same && fail "target was never written"
no_serials "$L/revive_5/REPORT_public.md"
grep -q "^VERDICT: ALIVE" "$L/revive_5/REPORT_public.md" || fail "verdict missing from public report"
echo "    G ok"

# ---------- H: finished ----------
boot H 600
[ -e "$L/revive_6" ] && fail "a new revive run started after done"
echo "    H ok"

echo "ALL E2E SCENARIOS PASSED"
grep '^VERDICT' "$L/revive_5/00_SUMMARY.txt"
echo "---- public report (revive_5) ----"
cat "$L/revive_5/REPORT_public.md"
