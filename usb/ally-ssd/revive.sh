#!/bin/bash
# ally-ssd-revive :: revive.sh - DESTRUCTIVE.
# Erases and tests ONLY the NVMe SSD whose serial number equals TARGET_SN in ally-ssd.conf
# (and whose model contains MODEL_MATCH). Two boots; state in <ALLYLOGS>/revive_state:
#   boot 1 : Sanitize Block Erase (AUSE) -> logs -> power off (full cold power cycle)
#   boot 2 : [Format NVM if still read-only] -> reload nvme driver with HMB off -> write ladder
#            4K..1G with read-back -> whole-disk unique-pattern write + verify -> reload with
#            HMB on -> ladder -> VERDICT -> power off
#   done   : show the last verdict, change nothing, power off
# Optional: a USB drive labelled ALLYBACKUP gets a full copy of the SSD before stage 1 erases it.
# Boot menu adds: nvme_core.default_ps_max_latency_us=0 nvme_core.io_timeout=255 pcie_aspm.policy=performance

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
CMD_TIMEOUT=900
PATF=/dev/shm/revive_pat
AESK=00112233445566778899aabbccddeeff
AESIV=0f0e0d0c0b0a09080706050403020100
CTRL=""; NS=""; SYSC=""; SYSB=""; SN=""; MN=""; FR=""

warn "SSD REVIVE - KEEP THE CHARGER CONNECTED, DO NOT TURN OFF."
runtime_nvme_params

if ! mount_logs; then
    bad "ERROR: cannot mount the USB log partition ($LOG_LABEL). Nothing was done."
    pause 120
    poweroff_now
fi
TARGET_SN=$(cfg_get TARGET_SN)
MODEL_MATCH=$(cfg_get MODEL_MATCH)
[ -z "$MODEL_MATCH" ] && MODEL_MATCH=MZVMA

refuse() { # refuse <message>: stop before touching anything
    bad "REVIVE NOT STARTED: $*"
    echo "Nothing was written to any SSD. Edit ally-ssd.conf on the $LOG_LABEL partition."
    echo "Detected NVMe drives:"
    for c in $(nvme_ctrls); do echo "  $(basename "$c"): $(idf "$c" mn)  sn=$(idf "$c" sn)"; done
    echo "Powering off in 120 s."
    pause 120
    poweroff_now
}
[ -n "$TARGET_SN" ] || refuse "TARGET_SN is empty. Run MODE=diag first: it writes ally-ssd.conf.revive with the serial filled in."
case "$TARGET_SN" in *[!A-Za-z0-9_.-]*) refuse "TARGET_SN '$TARGET_SN' contains unexpected characters." ;; esac

STATEF="$BASE/revive_state"
STAGE=1
if [ -f "$STATEF" ]; then
    read -r ST_STAGE ST_SN < "$STATEF"
    ST_STAGE=$(echo "$ST_STAGE" | tr -dc 'a-z0-9'); ST_SN=$(echo "$ST_SN" | tr -d '\r')
    [ "$ST_SN" = "$TARGET_SN" ] && [ -n "$ST_STAGE" ] && STAGE=$ST_STAGE
fi

if [ "$STAGE" = "done" ]; then
    last=$(find "$BASE" -maxdepth 1 -type d -name 'revive_*' 2>/dev/null | sort -V | tail -n 1)
    say "REVIVE ALREADY FINISHED for sn $TARGET_SN - nothing changed. Last log: ${last##*/}"
    [ -n "$last" ] && grep -E '^(VERDICT|ladder|full|cw|drive)' "$last/00_SUMMARY.txt" 2>/dev/null
    echo
    echo "To run it again: delete revive_state on the $LOG_LABEL partition. To stop: set MODE=diag or MODE=off."
    echo "Powering off in 90 s."
    pause 90
    poweroff_now
fi
if [ "$STAGE" != "1" ] && [ "$STAGE" != "2" ]; then
    refuse "unknown revive_state '$STAGE' - delete revive_state to start over."
fi

n=1; while [ -e "$BASE/revive_$n" ]; do n=$((n+1)); done
OUT="$BASE/revive_$n"; mkdir -p "$OUT"
PROG="$OUT/00_progress.txt"

# ---------- helpers ----------
S()     { sync -f "$BASE" 2>/dev/null; }
step()  { prog_end; echo "$(date '+%F %T') $*" | tee -a "$PROG"; S; }
run()   { # run <logname> <command...> -> command exit code
    local f="$OUT/$1.txt" rc; shift
    { echo "### $(date '+%F %T') :: $*"; timeout -k 10 "$CMD_TIMEOUT" "$@"; rc=$?; echo "### exit=$rc"; echo; } >>"$f" 2>&1
    S; return $rc
}
runsh() { # runsh <logname> "<shell>"
    local f="$OUT/$1.txt" rc; shift
    { echo "### $(date '+%F %T') :: $*"; timeout -k 10 "$CMD_TIMEOUT" bash -c "$*"; rc=$?; echo "### exit=$rc"; echo; } >>"$f" 2>&1
    S; return $rc
}
# resolve_target: find the controller and namespace 1 whose serial is TARGET_SN (exactly one).
# Device names are never assumed (nvme0 may be another drive, and names can change after a driver reload).
resolve_target() {
    local c b hits=0 nshits=0 cc="" nn=""
    for c in $(nvme_ctrls); do
        [ "$(idf "$c" sn)" = "$TARGET_SN" ] && { cc=$c; hits=$((hits+1)); }
    done
    [ "$hits" -eq 1 ] || return 1
    for b in $(nvme_nss); do
        [[ $b =~ n1$ ]] || continue
        [ "$(idf "$b" sn)" = "$TARGET_SN" ] && { nn=$b; nshits=$((nshits+1)); }
    done
    [ "$nshits" -eq 1 ] || return 1
    CTRL=$cc; NS=$nn
    SYSC=/sys/class/nvme/$(basename "$CTRL"); SYSB=/sys/block/$(basename "$NS")
    SN=$TARGET_SN; MN=$(idf "$CTRL" mn); FR=$(idf "$CTRL" fr)
    return 0
}
alive() {
    [ -n "$SYSC" ] && [ "$(cat "$SYSC/state" 2>/dev/null)" = "live" ] || return 1
    local s; s=$(cat "$SYSB/size" 2>/dev/null)
    [ -n "$s" ] && [ "$s" -gt 0 ]
}
waitdev() { local _; for _ in $(seq 1 "$1"); do resolve_target && alive && [ -c "$CTRL" ] && [ -b "$NS" ] && return 0; sleep 1; done; return 1; }
abort() { step "ABORT: $*"; bad "ABORTED: $*  -- take a photo of this screen. Powering off in 120 s."; S; pause 120; poweroff_now; }
safety() { # model must match; the target must not hold the boot/log media or anything mounted
    local m src
    if [ "$MODEL_MATCH" != "ANY" ]; then
        case "$MN" in *"$MODEL_MATCH"*) ;; *) abort "model '$MN' does not contain MODEL_MATCH='$MODEL_MATCH'" ;; esac
    fi
    for m in "$BOOTMNT" "$LOGMNT"; do
        src=$(findmnt -no SOURCE "$m" 2>/dev/null)
        case "$src" in "$NS"|"$NS"p*) abort "$NS holds $m - refusing" ;; esac
    done
    grep -qE "^$NS(p[0-9]+)? " /proc/mounts && abort "$NS has mounted partitions - refusing"
    return 0
}
cw() { cw_of "$CTRL"; }
smart_brief() { timeout 90 nvme smart-log "$CTRL" 2>/dev/null | grep -iE 'critical_warning|^temperature|percentage_used|data_units_written|media_errors' | tr -s ' ' | paste -sd ';' -; }
mon_line() {
    echo "alive=$(alive && echo y || echo n) wrGiB=$(awk '{printf "%.1f", $7*512/1073741824}' "$SYSB/stat" 2>/dev/null) rdGiB=$(awk '{printf "%.1f", $3*512/1073741824}' "$SYSB/stat" 2>/dev/null) | $(smart_brief)"
}
san_status() { # prints "<sstat> <sprog>" (decimal) or nothing
    local o st pr
    o=$(timeout 90 nvme sanitize-log "$CTRL" -o json 2>/dev/null)
    st=$(echo "$o" | grep -oE '"sstat"[[:space:]]*:[[:space:]]*[0-9]+' | head -n 1 | grep -oE '[0-9]+$')
    pr=$(echo "$o" | grep -oE '"sprog"[[:space:]]*:[[:space:]]*[0-9]+' | head -n 1 | grep -oE '[0-9]+$')
    if [ -z "$st" ]; then
        o=$(timeout 90 nvme sanitize-log "$CTRL" 2>/dev/null)
        st=$(echo "$o" | awk -F: '/SSTAT/{gsub(/[[:space:]]/,"",$2); print $2; exit}')
        pr=$(echo "$o" | awk -F: '/SPROG/{gsub(/[[:space:]]/,"",$2); print $2; exit}')
    fi
    [[ "$st" =~ ^(0x[0-9a-fA-F]+|[0-9]+)$ ]] || return 1
    [[ "$pr" =~ ^(0x[0-9a-fA-F]+|[0-9]+)$ ]] || pr=0
    echo "$(( st )) $(( pr ))"
}
hmb_state() {
    local o v
    o=$(timeout 90 nvme get-feature "$CTRL" --feature-id=0x0d -H 2>/dev/null)
    if echo "$o" | grep -iE 'EHM|Enable Host Memory' | grep -qi 'disabled'; then echo off; return; fi
    if echo "$o" | grep -iE 'EHM|Enable Host Memory' | grep -qi 'enabled'; then echo on; return; fi
    v=$(echo "$o" | grep -oE 'value:[[:space:]]*0x[0-9a-fA-F]+' | grep -oE '0x[0-9a-fA-F]+' | head -n 1)
    if [ -n "$v" ]; then if [ $(( v & 1 )) -eq 1 ]; then echo on; else echo off; fi; return; fi
    echo "?"
}
tweak() { # disable link/device power saving, long I/O timeout; log resulting state
    local d a; d=$(basename "$(readlink -f "$SYSC/device")")
    {
        echo "### tweak $(date '+%F %T') ctrl=$CTRL ns=$NS bdf=$d"
        echo on > "/sys/bus/pci/devices/$d/power/control" && echo "runtime pm: on"
        echo performance > /sys/module/pcie_aspm/parameters/policy
        echo "aspm policy: $(cat /sys/module/pcie_aspm/parameters/policy)"
        for a in l1_2_pcipm l1_1_pcipm l1_2_aspm l1_1_aspm l1_aspm l0s_aspm; do
            [ -w "/sys/bus/pci/devices/$d/link/$a" ] && echo 0 > "/sys/bus/pci/devices/$d/link/$a" && echo "$a=0"
        done
        timeout 90 nvme set-feature "$CTRL" --feature-id=0x0c --value=0
        timeout 90 nvme set-feature "$CTRL" --feature-id=0x02 --value=0
        [ -w "$SYSB/queue/io_timeout" ] && echo 255000 > "$SYSB/queue/io_timeout"
        echo "queue io_timeout_ms=$(cat "$SYSB/queue/io_timeout" 2>/dev/null) nvme_core.io_timeout=$(cat /sys/module/nvme_core/parameters/io_timeout 2>/dev/null) ps_max_latency_us=$(cat /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null) max_host_mem_size_mb=$(cat /sys/module/nvme/parameters/max_host_mem_size_mb 2>/dev/null)"
        timeout 90 nvme get-feature "$CTRL" --feature-id=0x0c -H
        timeout 90 nvme get-feature "$CTRL" --feature-id=0x02 -H
        timeout 90 nvme get-feature "$CTRL" --feature-id=0x0d -H
        lspci -vvv -s "$d" | grep -E 'LnkCap|LnkCtl|LnkSta|L1SubCtl'
        echo
    } >>"$OUT/$1.txt" 2>&1
    S
}
reload_nvme() { # reload_nvme <tag> [modprobe options] -> 0 ok
    local tag=$1 ok=1; shift
    if ! grep -q '^nvme ' /proc/modules; then step "nvme driver is built into the kernel - cannot reload ($tag)"; return 2; fi
    step "reloading nvme driver ($tag), options: ${*:-default}"
    for _ in 1 2 3; do run "20_reload_$tag" modprobe -r nvme && { ok=0; break; }; sleep 5; done
    if [ $ok -ne 0 ]; then step "modprobe -r nvme failed"; return 3; fi
    sleep 3
    runtime_nvme_params
    run "20_reload_$tag" modprobe nvme "$@" || { step "modprobe nvme failed"; return 4; }
    waitdev 90 || { step "SSD sn $TARGET_SN did not come back after reload"; return 5; }
    safety
    tweak "21_tweak_$tag"
    runsh "20_reload_$tag" 'dmesg -T | grep -i nvme | tail -20'
    step "driver reloaded ($tag): target now $CTRL/$NS, max_host_mem_size_mb=$(cat /sys/module/nvme/parameters/max_host_mem_size_mb 2>/dev/null) HMB feature=$(hmb_state)"
    return 0
}
BG_EL=0; MON=""; BAR=""; BAR_LABEL=""; BAR_TOTAL=0
bg_run() { # bg_run <logname> <deadline_s> <shell cmd> -> rc; 124 = deadline hit (process left behind)
    # BAR=w|r (+ BAR_LABEL, BAR_TOTAL bytes): show a progress bar from the target's written/read sectors
    local f="$OUT/$1.txt" dl=$2 t0 now pid rc lastmon fld="" f0="" cur
    shift 2
    echo "### $(date '+%F %T') :: $*" >>"$f"; S
    case $BAR in w) fld=7 ;; r) fld=3 ;; esac
    [ -n "$fld" ] && f0=$(blk_sectors "$NS" "$fld")
    t0=$(date +%s); lastmon=$t0; BG_EL=0
    bash -c "$*" >>"$f" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1
        now=$(date +%s); BG_EL=$(( now - t0 ))
        if [ -n "$f0" ] && [ $(( BG_EL % 5 )) -eq 0 ]; then
            cur=$(blk_sectors "$NS" "$fld")
            [ -n "$cur" ] && progress "$BAR_LABEL" $(( (cur - f0) * 512 )) "$BAR_TOTAL" 0 "$BG_EL" GB
        fi
        if [ -n "$MON" ] && [ $(( now - lastmon )) -ge 600 ]; then
            lastmon=$now; step "  ..${BG_EL}s $(mon_line)"
        fi
        if [ "$BG_EL" -ge "$dl" ]; then
            echo "### DEADLINE ${dl}s hit - killing (process may be stuck in D state)" >>"$f"
            pkill -KILL -P "$pid" 2>/dev/null; kill -KILL "$pid" 2>/dev/null
            S; return 124
        fi
    done
    wait "$pid"; rc=$?
    prog_end
    BG_EL=$(( $(date +%s) - t0 ))
    { echo "### exit=$rc after ${BG_EL}s"; echo; } >>"$f"; S
    return $rc
}
FAILSTEP=""; LADLOG=30_ladder
wtest() { # wtest <tag> <offset_MiB> <size_KiB> <deadline_s> -> 0 if written, read back and identical
    local tag=$1 offm=$2 sk=$3 dl=$4 bs cnt seek want got rc wel
    if [ "$sk" -lt 1024 ]; then bs=4096; cnt=$(( sk / 4 )); seek=$(( offm * 256 ))
    else bs=1048576; cnt=$(( sk / 1024 )); seek=$offm; fi
    want=$(dd if="$PATF" bs=$bs count=$cnt status=none | md5sum | cut -d' ' -f1)
    step "[$tag] write ${sk} KiB @ ${offm} MiB"
    bg_run "$LADLOG" "$dl" "dd if=$PATF of=$NS bs=$bs count=$cnt seek=$seek oflag=direct conv=fsync status=none"; rc=$?
    if [ $rc -ne 0 ]; then
        FAILSTEP="$tag write rc=$rc after ${BG_EL}s"
        step "[$tag] WRITE FAILED rc=$rc after ${BG_EL}s, controller alive=$(alive && echo yes || echo no)"
        return 1
    fi
    wel=$BG_EL
    rm -f /dev/shm/revive_rb.md5
    bg_run "$LADLOG" "$dl" "set -o pipefail; dd if=$NS bs=$bs count=$cnt skip=$seek iflag=direct status=none | md5sum | cut -d' ' -f1 > /dev/shm/revive_rb.md5"; rc=$?
    got=$(cat /dev/shm/revive_rb.md5 2>/dev/null)
    if [ $rc -ne 0 ] || [ "$want" != "$got" ]; then
        FAILSTEP="$tag readback rc=$rc want=$want got=${got:-none}"
        step "[$tag] READBACK FAILED rc=$rc want=$want got=${got:-none}"
        return 1
    fi
    step "[$tag] OK (write ${wel}s, read ${BG_EL}s)"
    return 0
}
ladder() { # ladder <tag> -> 0 if every step passed
    local t=$1 tot end mid
    LADLOG="30_ladder_$t"; FAILSTEP=""
    tot=$(( $(cat "$SYSB/size") / 2048 ))
    end=$(( tot - 256 )); mid=$(( tot / 2 ))
    wtest "$t-4K"      1      4        900  || return 1
    wtest "$t-1M"      2      1024     900  || return 1
    wtest "$t-16M"     16     16384    900  || return 1
    wtest "$t-128M"    64     131072   900  || return 1
    wtest "$t-1G"      1024   1048576  1800 || return 1
    wtest "$t-mid128M" "$mid" 131072   900  || return 1
    wtest "$t-end128M" "$end" 131072   900  || return 1
    return 0
}
fullverify() { # whole-disk write of a unique AES-CTR stream, then read back and compare -> 0 pass, 124 cap
    local mib gen g1 a b rc nb
    mib=$(( $(cat "$SYSB/size") / 2048 ))
    g1="head -c 1048576 /dev/zero | openssl enc -aes-128-ctr -nosalt -K $AESK -iv $AESIV"
    a=$(bash -c "$g1" 2>/dev/null | md5sum | cut -d' ' -f1)
    b=$(bash -c "$g1" 2>/dev/null | md5sum | cut -d' ' -f1)
    if [ "$(bash -c "$g1" 2>/dev/null | wc -c)" != 1048576 ] || [ "$a" != "$b" ]; then
        step "openssl stream unavailable -> badblocks fallback (cap 6 h)"
        MON=1; bg_run 40_fullverify 21600 "badblocks -wv -t random -b 4096 -c 4096 -o $OUT/41_badblocks_list.txt $NS"; rc=$?; MON=""
        nb=$(wc -l < "$OUT/41_badblocks_list.txt" 2>/dev/null || echo 0)
        [ $rc -eq 0 ] && [ "$nb" -gt 0 ] && rc=1
        return $rc
    fi
    gen="head -c $(( mib * 1048576 )) /dev/zero | openssl enc -aes-128-ctr -nosalt -K $AESK -iv $AESIV"
    step "full-disk write: $mib MiB of unique pattern (cap 5 h)"
    BAR_TOTAL=$(( mib * 1048576 ))
    MON=1; BAR=w; BAR_LABEL="Write 1/2"
    bg_run 40_fullverify 18000 "set -o pipefail; $gen | dd of=$NS bs=1M count=$mib iflag=fullblock oflag=direct status=none"; rc=$?
    MON=""; BAR=""
    if [ $rc -ne 0 ]; then step "full write FAILED rc=$rc after ${BG_EL}s"; return $rc; fi
    step "full write OK in ${BG_EL}s (~$(( mib / (BG_EL > 0 ? BG_EL : 1) )) MiB/s); verifying"
    MON=1; BAR=r; BAR_LABEL="Verify 2/2"
    bg_run 40_fullverify 7200 "cmp <($gen) <(dd if=$NS bs=1M count=$mib iflag=direct status=none)"; rc=$?
    MON=""; BAR=""
    if [ $rc -ne 0 ]; then step "full verify FAILED rc=$rc after ${BG_EL}s"; return $rc; fi
    step "full verify OK in ${BG_EL}s"
    return 0
}
sanitize_start() {
    run 04_sanitize nvme sanitize "$CTRL" --sanact=2 --ause && return 0
    run 04_sanitize nvme sanitize "$CTRL" --sanact=2 --ause --force && return 0
    return 1
}
SAN_RES=""
poll_sanitize() { # poll_sanitize <cap_s> -> 0 completed OK, 1 failed/not started, 2 controller died, 3 cap
    local cap=$1 t0 el ss st pr lastlog=0
    t0=$(date +%s)
    while :; do
        sleep 5
        el=$(( $(date +%s) - t0 ))
        ss=$(san_status); st=${ss%% *}; pr=${ss##* }
        echo "$(date '+%T') el=${el}s sstat=${st:-?} sprog=${pr:-?}" >>"$OUT/05_sanitize_poll.txt"; S
        if [ -n "$st" ]; then
            case $(( st & 7 )) in
                1|4) SAN_RES="completed OK in ${el}s (sstat=$st)"; return 0;;
                3)   SAN_RES="FAILED after ${el}s (sstat=$st)"; return 1;;
                0)   [ $el -ge 120 ] && { SAN_RES="never started (sstat=$st)"; return 1; };;
            esac
        fi
        alive || { SAN_RES="controller died during sanitize after ${el}s"; return 2; }
        [ $el -ge "$cap" ] && { SAN_RES="still running at cap ${cap}s (sstat=${st:-?})"; return 3; }
        progress "Erase" "${pr:-0}" 65535 0 "$el"
        if [ $(( el - lastlog )) -ge 60 ]; then lastlog=$el; step "  sanitize running ${el}s, progress $(( ${pr:-0} * 100 / 65535 ))%"; fi
    done
}
VERDICT=""; CW0=""; BK="see stage 1"; SAN="not run"; FMT=""; L1="not run"; L2="not run"; FULL="not run"; HMB1="-"; HMB2="-"
finish() { # finish <state to save, or empty to keep>
    local cwf gb
    [ -n "$1" ] && { echo "$1 $TARGET_SN" > "$STATEF"; S; }
    step "final logs"
    if alive; then
        run 90_final nvme smart-log "$CTRL"
        run 90_final nvme error-log "$CTRL" -e 16
        run 90_final nvme sanitize-log "$CTRL"
        run 90_final smartctl -x "$CTRL"
    else
        step "controller not live (state=$(cat "$SYSC/state" 2>/dev/null || echo none)) - device logs skipped"
    fi
    run 90_final lsblk -o NAME,SIZE,RO,MODEL,SERIAL
    runsh 91_dmesg 'dmesg -T'
    cwf=$(alive && cw)
    {
        echo "SSD REVIVE - STAGE $STAGE - ally-ssd-revive $TOOLKIT_VERSION  (RTC $(date '+%F %T'))"
        echo "drive            : $MN sn=$SN fw=$FR ($CTRL, $NS)"
        echo "kernel           : $(uname -r) | $(cat /proc/cmdline)"
        echo "cw at start      : ${CW0:-?} ($(cw_text "$CW0"))"
        echo "backup           : $BK"
        echo "sanitize         : $SAN"
        echo "format           : ${FMT:-not run}"
        echo "ladder #1        : $L1  [HMB $HMB1]"
        echo "full write/verify: $FULL"
        echo "ladder #2        : $L2  [HMB $HMB2]"
        echo "cw final         : ${cwf:-?}"
        echo "controller       : $(cat "$SYSC/state" 2>/dev/null || echo gone), size_sectors=$(cat "$SYSB/size" 2>/dev/null || echo -)"
        echo
        echo "VERDICT: $VERDICT"
        echo
        echo "== dmesg nvme"; dmesg -T | grep -iE 'nvme|aspm' | tail -n 40
        echo; echo "== progress"; cat "$PROG"
    } >"$OUT/00_SUMMARY.txt" 2>&1
    # Public report: key facts only; every serial number masked by write_report.
    gb=$(( $(cat "$SYSB/size" 2>/dev/null || echo 0) * 512 / 1000000000 ))
    {
        echo "### ally-ssd-revive revive report - stage $STAGE"
        echo
        echo "- toolkit: $TOOLKIT_VERSION"
        echo "- device: $(device_line)"
        echo "- SSD: $MN, firmware $FR, $gb GB, serial $SN"
        echo "- kernel: $(uname -r)"
        echo
        echo '```text'
        sed -n '/^cw at start/,/^VERDICT/p' "$OUT/00_SUMMARY.txt"
        echo '```'
        if alive; then
            echo
            echo "**SMART at the end**"
            echo '```text'
            smart_key "$CTRL"
            echo '```'
        fi
        echo
        echo "_Serial numbers are masked. Report form: ${REPORT_URL}_"
    } | write_report "$OUT/REPORT_public.md"
    S
    case $VERDICT in
        ALIVE*|"STAGE 1 done"*) ok "$VERDICT" ;;
        "WORKS ONLY"*)          warn "$VERDICT" ;;
        *)                      bad "$VERDICT" ;;
    esac
    echo "Logs: $LOG_LABEL/$(basename "$OUT")/00_SUMMARY.txt"
    echo "Report for GitHub (serials hidden): $LOG_LABEL/$(basename "$OUT")/REPORT_public.md"
    echo "Powering off in 20 s. When the screen goes dark you can unplug the stick."
    pause 20
    poweroff_now
}
start_common() {
    runsh 01_env 'uname -a; cat /proc/cmdline; nvme version; lsmod | grep -E "^nvme"; lspci -nn | grep -iE "nvme|non-volatile"; nvme list'
    if ! waitdev 60; then
        runsh 01_env 'lspci -nn; dmesg -T | grep -iE "nvme|pci" | tail -80'
        if [ -z "$CTRL" ] && [ "$STAGE" = 1 ]; then
            refuse "no NVMe drive with serial '$TARGET_SN' found."
        fi
        VERDICT="SSD sn $TARGET_SN NOT DETECTED / not live after cold boot -> dead at PCIe level, replace the SSD."
        finish ""
    fi
    safety
    step "target $MN sn=$SN fw=$FR ($CTRL, $NS)"
    tweak 02_tweak
    run 03_pre nvme smart-log "$CTRL"
    run 03_pre nvme sanitize-log "$CTRL"
    run 03_pre nvme error-log "$CTRL" -e 16
    runsh 03_pre 'dmesg -T | grep -iE "nvme|aspm" | tail -40'
    CW0=$(cw)
    step "critical_warning = ${CW0:-?} ($(cw_text "$CW0")); sanitize-log = $(san_status)"
}

# ================= STAGE 1: sanitize, then cold power cycle =================
if [ "$STAGE" = "1" ]; then
    step "ally-ssd-revive $TOOLKIT_VERSION - STAGE 1/2: sanitize block erase (target sn $TARGET_SN, model match '$MODEL_MATCH')"
    start_common
    # Optional backup: if a USB drive labelled ALLYBACKUP is connected, nothing is erased
    # until the whole SSD has been copied to it (resumes at the next boot if interrupted).
    if backup_mount; then
        step "backup drive $BK_LABEL mounted ($BK_FS, $(( $(bk_free) / 1000000000 )) GB free)"
        warn "Copying the SSD to $BK_LABEL before erasing it. Can take 1-3 hours."
        backup_ns "$NS" "$OUT/03_backup.txt"; brc=$?
        step "backup: rc=$brc $BK_RES"
        if [ $brc -eq 2 ]; then
            abort "backup to $BK_LABEL not complete: $BK_RES. NOTHING WAS ERASED. Use a bigger exFAT drive, or disconnect $BK_LABEL to erase without a backup."
        elif [ $brc -ne 0 ]; then
            abort "backup to $BK_LABEL not complete: $BK_RES. NOTHING WAS ERASED. Boot again to continue the copy, or disconnect $BK_LABEL to erase without a backup."
        fi
        BK="$BK_RES"
        backup_umount
    elif [ -n "$BK_NOTE" ]; then
        abort "$BK_NOTE. NOTHING WAS ERASED. Fix it, or disconnect $BK_LABEL to erase without a backup."
    else
        BK="none (no $BK_LABEL drive connected)"
    fi
    step "backup: $BK"
    warn "Erasing $MN (sanitize block erase)..."
    if sanitize_start; then
        SAN="started"
    else
        ss=$(san_status); st=${ss%% *}
        if [ -n "$st" ] && [ $(( st & 7 )) -eq 2 ]; then
            SAN="started (nvme-cli rc!=0)"
        else
            step "sanitize refused -> Format NVM ses=1, then retry"
            run 04_format nvme format "$NS" --ses=1 --force --timeout=600000; frc=$?
            FMT="rc=$frc cw_after=$(cw)"; step "format $FMT"
            if sanitize_start; then SAN="started after format"; else SAN="REFUSED (also after format)"; fi
        fi
    fi
    if [ "${SAN#started}" != "$SAN" ]; then
        step "sanitize $SAN - polling"
        poll_sanitize 3600
        SAN="$SAN; $SAN_RES"
        if [ "${SAN_RES#FAILED}" != "$SAN_RES" ] && alive; then
            run 04_sanitize nvme sanitize "$CTRL" --sanact=1 || run 04_sanitize nvme sanitize "$CTRL" --sanact=1 --force
            SAN="$SAN; exit-failure-mode rc=$?"
        fi
    fi
    step "sanitize: $SAN"
    if alive; then
        run 06_post nvme ns-rescan "$CTRL"; sleep 3
        run 06_post nvme smart-log "$CTRL"
        run 06_post nvme sanitize-log "$CTRL"
        step "critical_warning after sanitize = $(cw)"
    fi
    VERDICT="STAGE 1 done (sanitize: $SAN). Boot the stick again for STAGE 2 (write tests, 2-6 h, charger on)."
    finish 2
fi

# ================= STAGE 2: write tests =================
step "ally-ssd-revive $TOOLKIT_VERSION - STAGE 2/2: write tests (target sn $TARGET_SN)"
start_common
ss=$(san_status); st=${ss%% *}
if [ -n "$st" ] && [ $(( st & 7 )) -eq 2 ]; then
    step "sanitize from boot 1 still in progress - waiting"
    poll_sanitize 3600; SAN="resumed in boot 2: $SAN_RES"
else
    SAN="state at boot 2: sstat=${st:-?}"
fi
CW1=$(cw)
if alive && [ -n "$CW1" ] && [ $(( CW1 & 8 )) -ne 0 ]; then
    step "read-only flag set (cw=${CW1:-?}) -> Format NVM ses=1"
    run 04_format nvme format "$NS" --ses=1 --force --timeout=600000; frc=$?
    run 04_format nvme ns-rescan "$CTRL"; sleep 3
    CW1=$(cw); FMT="rc=$frc cw_after=${CW1:-?}"
    step "format $FMT"
fi
if ! alive; then
    VERDICT="CONTROLLER LOST before write tests (sanitize/format). Replace the SSD."
    finish "done"
fi
if [ -n "$CW1" ] && [ $(( CW1 & 8 )) -ne 0 ]; then
    VERDICT="STILL READ-ONLY after sanitize + format (cw=${CW1:-?}). Replace the SSD."
    finish "done"
fi

dd if=/dev/urandom of="$PATF" bs=1M count=1024 status=none
[ "$(stat -c %s "$PATF" 2>/dev/null)" = 1073741824 ] || abort "cannot create 1 GiB pattern in /dev/shm (nothing written to the SSD yet)"
HMBMODE=default
reload_nvme hmboff max_host_mem_size_mb=0 && [ "$(cat /sys/module/nvme/parameters/max_host_mem_size_mb 2>/dev/null)" = 0 ] && HMBMODE=off
if ! alive; then run 20_reload_fix modprobe nvme; waitdev 90; fi
if ! alive; then
    VERDICT="SSD LOST after nvme driver reload (before any write). See logs."
    finish "done"
fi
safety
HMB1="$HMBMODE (max_host_mem_size_mb=$(cat /sys/module/nvme/parameters/max_host_mem_size_mb 2>/dev/null), feature=$(hmb_state))"
say "Write tests, HMB $HMBMODE ..."
step "ladder #1, HMB: $HMB1"
if ladder "hmb$HMBMODE"; then L1=PASS; else L1="FAIL at $FAILSTEP"; fi
step "ladder #1: $L1; cw=$(alive && cw); alive=$(alive && echo yes || echo no)"

GB=$(( $(cat "$SYSB/size" 2>/dev/null || echo 0) * 512 / 1000000000 ))
if [ "$L1" = PASS ]; then
    say "Full-disk write + verify ($GB GB, can take 2-5 h)..."
    fullverify; frc=$?
    case $frc in 0) FULL=PASS;; 124) FULL="NOT FINISHED (time cap)";; *) FULL="FAIL rc=$frc";; esac
    step "full write/verify: $FULL; cw=$(alive && cw); alive=$(alive && echo yes || echo no)"
    if [ "$FULL" = PASS ] && [ "$HMBMODE" = off ] && alive; then
        say "Write tests with HMB on ..."
        if reload_nvme hmbon && alive; then
            HMB2="on (max_host_mem_size_mb=$(cat /sys/module/nvme/parameters/max_host_mem_size_mb 2>/dev/null), feature=$(hmb_state))"
            step "ladder #2, HMB: $HMB2"
            if ladder hmbon; then L2=PASS; else L2="FAIL at $FAILSTEP"; fi
        else
            L2="driver reload with HMB on failed"
        fi
        step "ladder #2: $L2; cw=$(alive && cw); alive=$(alive && echo yes || echo no)"
    fi
fi

CWF=$(alive && cw)
RO=""
[ -n "$CWF" ] && [ $(( CWF & 8 )) -ne 0 ] && RO=" WARNING: read-only flag is set again (cw=$CWF)."
if [ "$L1" != PASS ]; then
    VERDICT="DEAD: write failed in ladder #1 ($L1, HMB $HMBMODE). Replace the SSD."
elif [ "$FULL" != PASS ]; then
    VERDICT="UNRELIABLE: small writes OK, but full-disk write/verify: $FULL. Replace the SSD."
elif [ "$HMBMODE" != off ]; then
    VERDICT="ALIVE (tested with default HMB): full $GB GB write+verify passed. Usable, but it already locked itself once."
elif [ "$L2" = PASS ]; then
    VERDICT="ALIVE: full $GB GB write+verify passed with HMB off, and writes with HMB on passed. Usable, but it already locked itself once."
else
    VERDICT="WORKS ONLY WITHOUT HMB: full write+verify OK with HMB off; HMB on: $L2. Replace the SSD (Windows workaround: StorPort HMBAllocationPolicy=0)."
fi
VERDICT="$VERDICT$RO"
finish "done"
