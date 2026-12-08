#!/usr/bin/env bash
# End-to-end test of the built USB image in QEMU (UEFI/OVMF, KVM when available).
#
# The image boots as a USB stick next to two emulated NVMe drives:
#   nvme "DECOY0001"  enumerated FIRST, filled with random data - must never change
#   nvme "TESTSN01"   3 GiB target, model "QEMU NVMe Ctrl"
#
# Scenarios (each is a full boot that must power off by itself):
#   A  MODE=diag                                -> diag_1 summary lists both drives, nothing written
#   B  MODE=revive, TARGET_SN empty             -> refused, nothing written
#   C  MODE=revive, right serial, wrong model   -> aborted by MODEL_MATCH, nothing written
#   D  MODE=revive, unknown serial              -> refused, nothing written
#   E  MODE=revive, TARGET_SN=TESTSN01          -> stage 1 done, revive_state "2 TESTSN01"
#   F  (same config, next boot)                 -> stage 2: write ladder, full write+verify, VERDICT ALIVE
#   G  (same config, next boot)                 -> "already finished", nothing new
# After every boot the decoy drive is checked bit-for-bit.
#
#   test/e2e.sh dist/ally-ssd-revive-<version>.img
set -euo pipefail
IMG=${1:?usage: test/e2e.sh <image>}
T=${T:-e2e}
TARGET_SN=TESTSN01
DECOY_SN=DECOY0001
PHASE=init
L=""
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

truncate -s 3G "$T/target.img"
head -c 64M /dev/urandom > "$T/decoy.img"
DECOY_SUM=$(sha256sum < "$T/decoy.img")

pick() { local f; for f in "$@"; do [ -f "$f" ] && { echo "$f"; return 0; }; done; return 1; }
OVMF_CODE=$(pick /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd) || { echo "OVMF firmware not found"; exit 1; }
OVMF_VARS=$(pick /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd) || { echo "OVMF vars not found"; exit 1; }
if [ -w /dev/kvm ]; then ACCEL=(-machine "q35,accel=kvm" -cpu host); else ACCEL=(-machine "q35,accel=tcg" -cpu max); echo "WARNING: no KVM, using TCG (slow)"; fi

fail() {
    echo "FAIL: $*"
    echo "---- serial console (last 80 lines) ----"; tail -n 80 "$T/serial-$PHASE.log" 2>/dev/null || true
    exit 1
}
setcfg() { printf '%s\n' "$@" > "$T/ally-ssd.conf"; mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf; }
getlogs() { rm -rf "$T/logs-$PHASE"; mkdir -p "$T/logs-$PHASE"; mcopy -s -n -i "$U2" "::/*" "$T/logs-$PHASE/"; L="$T/logs-$PHASE"; }
boot() { # boot <phase> <timeout_s>
    PHASE=$1
    echo "==> [$PHASE] booting (timeout $2 s)"
    cp "$OVMF_VARS" "$T/vars.fd"
    local t0=$SECONDS
    timeout "$2" qemu-system-x86_64 "${ACCEL[@]}" -smp 4 -m 6144 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$T/vars.fd" \
        -device qemu-xhci,id=xhci \
        -drive if=none,id=usb,format=raw,file="$T/usb.img" \
        -device usb-storage,bus=xhci.0,drive=usb,bootindex=1 \
        -drive if=none,id=decoy,format=raw,file="$T/decoy.img" \
        -device nvme,serial=$DECOY_SN,drive=decoy \
        -drive if=none,id=target,format=raw,file="$T/target.img" \
        -device nvme,serial=$TARGET_SN,drive=target \
        -nic none -display none -no-reboot \
        -serial file:"$T/serial-$PHASE.log" || fail "VM did not power off by itself (rc=$?)"
    echo "    powered off after $(( SECONDS - t0 )) s"
    [ "$(sha256sum < "$T/decoy.img")" = "$DECOY_SUM" ] || fail "DECOY DRIVE WAS MODIFIED"
    echo "    decoy drive unchanged"
    getlogs
}
target_blank() { cmp -s -n $(( 3 << 30 )) "$T/target.img" /dev/zero; }

# ---------- A: diagnostics ----------
setcfg "MODE=diag"
boot A 1200
S="$L/diag_1/00_SUMMARY.txt"
[ -f "$S" ] || fail "no diag summary"
grep -q "sn=$TARGET_SN" "$S" || fail "target missing from diag summary"
grep -q "sn=$DECOY_SN" "$S"  || fail "decoy missing from diag summary"
grep -q "No NVMe drive reports read-only mode" "$S" || fail "unexpected read-only hint"
target_blank || fail "diag wrote to the target"
grep -q ' ro=1' "$L/diag_1/00_progress.txt" || fail "NVMe not switched to read-only"
grep -q ' ro=0' "$L/diag_1/00_progress.txt" && fail "an NVMe stayed writable during diag"
echo "    A ok"

# ---------- B: revive without serial ----------
setcfg "MODE=revive" "TARGET_SN="
boot B 600
[ -e "$L/revive_state" ] && fail "state written without serial"
ls -d "$L"/revive_* >/dev/null 2>&1 && fail "revive started without serial"
target_blank || fail "B wrote to the target"
echo "    B ok"

# ---------- C: right serial, model guard ----------
setcfg "MODE=revive" "TARGET_SN=$TARGET_SN"
boot C 600
grep -q "ABORT: model 'QEMU NVMe Ctrl' does not contain MODEL_MATCH='MZVMA'" "$L/revive_1/00_progress.txt" || fail "model guard did not trigger"
[ -e "$L/revive_state" ] && fail "state written after abort"
target_blank || fail "C wrote to the target"
echo "    C ok"

# ---------- D: unknown serial ----------
setcfg "MODE=revive" "TARGET_SN=NOSUCHSN" "MODEL_MATCH=ANY"
boot D 600
[ -e "$L/revive_state" ] && fail "state written for unknown serial"
[ -f "$L/revive_2/00_SUMMARY.txt" ] && fail "revive ran for unknown serial"
target_blank || fail "D wrote to the target"
echo "    D ok"

# ---------- E: stage 1 ----------
printf 'MODE=revive\r\nTARGET_SN="%s"   # CRLF + quotes + comment, like Windows Notepad\r\nMODEL_MATCH=QEMU\r\n' "$TARGET_SN" > "$T/ally-ssd.conf"
mcopy -o -i "$U2" "$T/ally-ssd.conf" ::/ally-ssd.conf
boot E 1200
grep -q "STAGE 1 done" "$L/revive_3/00_SUMMARY.txt" || fail "stage 1 did not finish"
[ "$(cat "$L/revive_state")" = "2 $TARGET_SN" ] || fail "bad state after stage 1: $(cat "$L/revive_state")"
echo "    E ok"

# ---------- F: stage 2 ----------
boot F 2400
grep -q "^VERDICT: ALIVE: full 3 GB write+verify passed with HMB off" "$L/revive_4/00_SUMMARY.txt" \
    || fail "stage 2 verdict: $(grep VERDICT "$L/revive_4/00_SUMMARY.txt" 2>/dev/null)"
grep -q "full write/verify: PASS" "$L/revive_4/00_SUMMARY.txt" || fail "full verify missing"
[ "$(cat "$L/revive_state")" = "done $TARGET_SN" ] || fail "bad state after stage 2"
target_blank && fail "target was never written"
echo "    F ok"

# ---------- G: finished ----------
boot G 600
[ -e "$L/revive_5" ] && fail "a new revive run started after done"
echo "    G ok"

echo "ALL E2E SCENARIOS PASSED"
grep '^VERDICT' "$L/revive_4/00_SUMMARY.txt"
