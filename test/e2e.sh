#!/usr/bin/env bash
# End-to-end test of the built USB image in QEMU (UEFI/OVMF, KVM when available).
#
# The image boots as a removable USB stick next to two emulated NVMe drives, with Secure Boot ON
# (OVMF with Microsoft keys enrolled, SMM) except in scenario K, which covers Secure Boot OFF:
#   nvme "DECOY0001"  enumerated FIRST, filled with random data - must never change
#   nvme "TESTSN01"   3 GiB target filled with random data, model "QEMU NVMe Ctrl"
# and, in some boots, a USB backup drive labelled ALLYBACKUP (exFAT).
#
# Scenarios (each is a full boot that must power off by itself). Keys for the on-screen menu are
# pressed through QMP (test/qmp_keys.py) and reach the guest as keyboards, read by menu.py via evdev.
#   K  MODE=inputtest, Secure Boot OFF, keys pressed  -> every key in inputtest_1.txt, nothing written
#   A  MODE=diag, target reports READ-ONLY, 4 GiB ALLYBACKUP connected, Secure Boot + kernel lockdown
#        -> summary + hint, ally-ssd.conf.revive for TESTSN01, target copied to ALLYBACKUP as a
#           valid disk.vhd (decoy not copied), REPORT_public.md without serials, NVMe untouched;
#           menu: no erase item (model not MZVMA), Copy -> already complete, summary viewer, Power off
#   B  ally-ssd.conf.revive renamed to ally-ssd.conf  -> aborted by MODEL_MATCH=MZVMA, nothing written
#   C  MODE=revive, TARGET_SN empty                   -> refused, nothing written
#   D  MODE=revive, unknown serial                    -> refused, nothing written
#   E  right serial + model, 1 GiB ALLYBACKUP         -> backup impossible, aborted BEFORE the erase
#   F  MODE=diag + MODEL_MATCH (CRLF config), menu: tap and B on the erase confirmation do nothing,
#      a 3 s hold arms the revive -> stage 1 in the same boot, backup from A reused
#   G  (armed config, next boot)                      -> stage 2: write tests, VERDICT ALIVE, report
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
KEYS=()        # qmp_keys.py steps: press keys in the on-screen menu during the boot
SECUREBOOT=1   # 1: OVMF with Microsoft keys enrolled (Secure Boot on), 0: plain OVMF (off)
SUDO=""; [ "$(id -u)" = 0 ] || SUDO=sudo
export MTOOLS_SKIP_CHECK=1

rm -rf "$T"; mkdir -p "$T"
cp --sparse=always "$IMG" "$T/usb.img"
P1_OFF=$(sfdisk -J "$T/usb.img" | jq '.partitiontable.partitions[0].start * 512')
P2_OFF=$(sfdisk -J "$T/usb.img" | jq '.partitiontable.partitions[1].start * 512')
U1="$T/usb.img@@$P1_OFF"
U2="$T/usb.img@@$P2_OFF"

# serial console + short on-screen pauses for the test copy only
mcopy -i "$U1" ::/boot/grub/grub.cfg "$T/grub.cfg"
sed -i 's/^set allyssd_extra=""$/set allyssd_extra="console=tty0 console=ttyS0,115200n8 allyssd.fast=1"/' "$T/grub.cfg"
grep -q 'allyssd.fast=1' "$T/grub.cfg"
mcopy -o -i "$U1" "$T/grub.cfg" ::/boot/grub/grub.cfg

head -c 3G /dev/urandom > "$T/target.img"
TARGET_SUM=$(sha256sum < "$T/target.img")
head -c 64M /dev/urandom > "$T/decoy.img"
DECOY_SUM=$(sha256sum < "$T/decoy.img")
truncate -s 4G "$T/backup.img";       mkfs.exfat -L ALLYBACKUP "$T/backup.img" >/dev/null
truncate -s 1G "$T/backup-small.img"; mkfs.exfat -L ALLYBACKUP "$T/backup-small.img" >/dev/null

pick() { local f; for f in "$@"; do [ -f "$f" ] && { echo "$f"; return 0; }; done; return 1; }
OVMF_CODE=$(pick /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd) || { echo "OVMF firmware not found"; exit 1; }
OVMF_VARS=$(pick /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd) || { echo "OVMF vars not found"; exit 1; }
OVMF_SB_CODE=$(pick /usr/share/OVMF/OVMF_CODE_4M.secboot.fd) || { echo "OVMF Secure Boot firmware not found"; exit 1; }
OVMF_SB_VARS=$(pick /usr/share/OVMF/OVMF_VARS_4M.ms.fd) || { echo "OVMF vars with Microsoft keys not found"; exit 1; }
if [ -w /dev/kvm ]; then ACCEL=(-machine "q35,smm=on,accel=kvm" -cpu host); else ACCEL=(-machine "q35,smm=on,accel=tcg" -cpu max); echo "WARNING: no KVM, using TCG (slow)"; fi

fail() {
    echo "FAIL: $*"
    echo "---- serial console (last 80 lines) ----"; tail -n 80 "$T/serial-$PHASE.log" 2>/dev/null | tr '\r' '\n' | tail -n 80 || true
    exit 1
}
setcfg() { printf '%s\n' "$@" > "$T/ally-ssd.conf"; mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf; }
getlogs() { rm -rf "$T/logs-$PHASE"; mkdir -p "$T/logs-$PHASE"; mcopy -s -n -i "$U2" "::/*" "$T/logs-$PHASE/"; L="$T/logs-$PHASE"; }
boot() { # boot <phase> <timeout_s>   (uses TGT_OPT, BKP, KEYS and SECUREBOOT)
    PHASE=$1
    local bk=() kb=() fw=() qpid rc
    [ -n "$BKP" ] && bk=(-drive "if=none,id=bkp,format=raw,file=$BKP" -device "usb-storage,bus=xhci.0,drive=bkp")
    rm -f "$T/qmp.sock" "$T/serial-$PHASE.log"
    [ ${#KEYS[@]} -gt 0 ] && kb=(-qmp "unix:$T/qmp.sock,server=on,wait=off" -device "usb-kbd,bus=xhci.0")
    if [ "$SECUREBOOT" = 1 ]; then
        cp "$OVMF_SB_VARS" "$T/vars.fd"
        fw=(-global "driver=cfi.pflash01,property=secure,value=on"
            -drive "if=pflash,format=raw,readonly=on,file=$OVMF_SB_CODE" -drive "if=pflash,format=raw,file=$T/vars.fd")
    else
        cp "$OVMF_VARS" "$T/vars.fd"
        fw=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$T/vars.fd")
    fi
    echo "==> [$PHASE] booting (timeout $2 s, Secure Boot $([ "$SECUREBOOT" = 1 ] && echo on || echo off))${TGT_OPT:+ target$TGT_OPT}${BKP:+ backup=${BKP##*/}}${KEYS[*]:+ keys: ${KEYS[*]}}"
    local t0=$SECONDS
    timeout "$2" qemu-system-x86_64 "${ACCEL[@]}" -smp 4 -m 6144 "${fw[@]}" \
        -device qemu-xhci,id=xhci \
        -drive if=none,id=usb,format=raw,file="$T/usb.img" \
        -device usb-storage,bus=xhci.0,drive=usb,bootindex=1,removable=on \
        "${bk[@]}" "${kb[@]}" \
        -drive if=none,id=decoy,format=raw,file="$T/decoy.img" \
        -device nvme,serial=$DECOY_SN,drive=decoy \
        -drive if=none,id=target,format=raw,file="$T/target.img" \
        -device "nvme,serial=$TARGET_SN,drive=target$TGT_OPT" \
        -nic none -display none -no-reboot \
        -serial file:"$T/serial-$PHASE.log" &
    qpid=$!
    if [ ${#KEYS[@]} -gt 0 ]; then
        if ! python3 "$(dirname "$0")/qmp_keys.py" "$T/qmp.sock" "$T/serial-$PHASE.log" "${KEYS[@]}"; then
            kill "$qpid" 2>/dev/null; wait "$qpid" 2>/dev/null
            fail "menu driver failed"
        fi
    fi
    rc=0; wait "$qpid" || rc=$?
    [ "$rc" -eq 0 ] || fail "VM did not power off by itself (rc=$rc)"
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

# ---------- K: button test (keys pressed through QMP) ----------
setcfg "MODE=inputtest"
KEYS=("wait=[menu: inputtest]" tap=up tap=down tap=ret tap=esc); SECUREBOOT=0
boot K 600
KEYS=(); SECUREBOOT=1
grep -aq "secure boot: disabled" "$T/serial-K.log" || fail "K must run with Secure Boot off: $(grep -ao 'secure boot: [a-z]*' "$T/serial-K.log")"
K="$L/inputtest_1.txt"
[ -f "$K" ] || fail "no button test log"
for k in KEY_UP KEY_DOWN KEY_ENTER KEY_ESC "== /proc/bus/input/devices" "== summary"; do
    grep -q "$k" "$K" || fail "button test log has no $k: $(tail -n 20 "$K")"
done
grep -q "Button test done" "$T/serial-K.log" || fail "button test did not finish"
target_same || fail "button test wrote to the target"
echo "    K ok: $(grep -c 'type=1 ' "$K") key events logged"

# ---------- A: diagnostics, read-only target, backup drive, on-screen menu ----------
setcfg "MODE=diag"
TGT_OPT=",smart_critical_warning=8"; BKP="$T/backup.img"
# menu items here (model not MZVMA -> no erase): Copy, Show summary, Power off
KEYS=("wait=[menu: main]" tap=ret "wait=menu: rc=11" "wait=[menu: main]"
      tap=down tap=ret "wait=[menu: summary]" tap=down tap=esc "wait=[menu: main]" tap=down tap=ret)
boot A 1800
TGT_OPT=""; BKP=""; KEYS=()
P="$L/diag_1/00_progress.txt"
grep -q "backup /dev/nvme[0-9]n1: rc=0 already complete" "$P" || fail "Copy from the menu: $(grep 'backup' "$P")"
grep -q "menu: rc=10" "$P" || fail "Power off was not chosen in the menu: $(grep 'menu' "$P")"
grep -q "menu: rc=12" "$P" && fail "erase chosen in A"
grep -q "Revive not offered: model not tested" "$T/serial-A.log" || fail "untested model offered for revive"
grep -q "ERASE + REVIVE" "$T/serial-A.log" && fail "erase item shown for an untested model"
M="$L/diag_1/20_menu.txt"
for want in "input devices: .*QEMU QEMU USB Keyboard" "KEY_ENTER 1 -> ok" "KEY_DOWN 1 -> down" "selected 11:Copy" \
            "menu end: exit code 11" "selected 10:Power off" "menu end: exit code 10"; do
    grep -q "$want" "$M" || fail "menu log $M lacks '$want': $(cat "$M" 2>&1)"
done
echo "    menu: Copy -> already complete, summary viewer, Power off (all presses in 20_menu.txt)"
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
grep -q "secure boot: enabled; lockdown: integrity" "$L/diag_1/00_progress.txt" \
    || fail "diag did not run with Secure Boot + kernel lockdown: $(grep -o 'secure boot.*' "$L/diag_1/00_progress.txt")"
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

# ---------- F: diag -> erase armed in the on-screen menu -> stage 1 in the same boot ----------
printf 'MODE=diag\r\nMODEL_MATCH="QEMU"   # CRLF + quotes + comment, like Windows Notepad\r\n' > "$T/ally-ssd.conf"
mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf
TGT_OPT=",smart_critical_warning=8"; BKP="$T/backup.img"
# Copy, ERASE: a tap and B on the confirmation do nothing; a 3 s hold arms the revive
KEYS=("wait=[menu: main]" tap=down tap=ret "wait=[menu: confirm]" tap=ret tap=esc "wait=[menu: main]"
      tap=ret "wait=[menu: confirm]" hold=ret:3.6)
boot F 2400
TGT_OPT=""; BKP=""; KEYS=()
P="$L/diag_2/00_progress.txt"
[ "$(grep -c 'menu: rc=' "$P")" = 1 ] && grep -q "menu: rc=12" "$P" || fail "menu result: $(grep 'menu' "$P")"
grep -q "revive armed from the on-screen menu for sn $TARGET_SN" "$P" || fail "revive not armed from the menu"
mcopy -n -i "$U2" ::/ally-ssd.conf "$T/armed.conf"
grep -qx 'MODE=revive' "$T/armed.conf" && grep -qx "TARGET_SN=$TARGET_SN" "$T/armed.conf" && grep -qx 'MODEL_MATCH=QEMU' "$T/armed.conf" \
    || fail "armed ally-ssd.conf: $(cat "$T/armed.conf")"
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
