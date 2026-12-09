#!/bin/bash
# ally-ssd-revive :: diag.sh - READ-ONLY NVMe diagnostics.
# Every NVMe block device is switched to read-only before anything else happens.
# Collects identify / SMART / error log / self-test / partition layout / ESP listing and a
# full-surface read test, writes everything to <ALLYLOGS>/diag_N/, then powers off.

# shellcheck source=common.sh
. "$(dirname "$0")/common.sh"
CMD_TIMEOUT=180
READ_DEADLINE=2700        # seconds per namespace for the full-surface read (45 min)

warn "SSD DIAGNOSTICS (read-only) - do not turn off, it powers off by itself."

# ---------- 1. protect NVMe: set every NVMe block device read-only ----------
for _ in $(seq 1 30); do ls /dev/nvme* >/dev/null 2>&1 && break; sleep 1; done
for b in /dev/nvme*n*; do [ -b "$b" ] && blockdev --setro "$b"; done

# ---------- 2. log destination (USB only, never NVMe) ----------
if ! mount_logs; then
    bad "ERROR: cannot mount the USB log partition ($LOG_LABEL). Take a photo of this screen."
    pause 120
    poweroff_now
fi
n=1; while [ -e "$BASE/diag_$n" ]; do n=$((n+1)); done
OUT="$BASE/diag_$n"
mkdir -p "$OUT"
PROG="$OUT/00_progress.txt"

step()  { prog_end; echo "$(date '+%F %T') $*" | tee -a "$PROG"; sync; }
run()   { # run <logname> <command...> -> command exit code
    local f="$OUT/$1.txt" rc; shift
    { echo "### $(date '+%F %T') :: $*"; timeout -k 10 "$CMD_TIMEOUT" "$@"; rc=$?; echo "### exit=$rc"; echo; } >>"$f" 2>&1
    sync; return $rc
}
runsh() { # runsh <logname> "<shell pipeline>"
    local f="$OUT/$1.txt" rc; shift
    { echo "### $(date '+%F %T') :: $*"; timeout -k 10 "$CMD_TIMEOUT" bash -c "$*"; rc=$?; echo "### exit=$rc"; echo; } >>"$f" 2>&1
    sync; return $rc
}

step "ally-ssd-revive $TOOLKIT_VERSION diag; log dir $OUT; console font ${UI_FONT:-default}; secure boot: $(sb_state); lockdown: $(lockdown_state)"
for b in /dev/nvme*n*; do [ -b "$b" ] && echo "$b ro=$(blockdev --getro "$b")"; done >>"$PROG"; sync

# ---------- 3. system context ----------
step "system info"
run 01_system  cat /proc/cmdline
run 01_system  uname -a
run 01_system  cat /etc/os-release
run 01_system  dmidecode -t bios -t system -t baseboard
run 01_system  efibootmgr -v
run 02_pci     lspci -nn
runsh 02_pci   'for d in $(lspci -D | grep -i "non-volatile" | cut -d" " -f1); do lspci -vvv -s "$d"; done'
run 03_blk     lsblk -o NAME,SIZE,TYPE,RO,MODEL,SERIAL,FSTYPE,LABEL,PARTTYPE,PARTLABEL
run 03_blk     blkid
runsh 03_blk   'grep -H . /sys/module/nvme_core/parameters/* /sys/module/nvme/parameters/* 2>/dev/null'
runsh 01_system 'ls /usr/share/consolefonts /usr/share/kbd/consolefonts 2>/dev/null | grep -iE "terminus.*32|ter-v32|latarcyrheb-sun32|solar24x32|sun12x22"; cat /sys/class/graphics/fb0/name 2>&1; dmesg | grep -i fbcon'
runsh 01_system 'mokutil --sb-state 2>&1; cat /sys/kernel/security/lockdown 2>&1; dmesg | grep -iE "secure ?boot|lockdown"'

CTRLS=$(nvme_ctrls)
NSS=$(nvme_nss)

# ---------- 4. NVMe identify + health (most important, done first) ----------
step "nvme identify + smart (controllers: ${CTRLS:-NONE})"
run 04_nvme_list nvme list
run 04_nvme_list nvme list-subsys
for c in $CTRLS; do
    s=$(basename "$c")
    run "05_${s}_id-ctrl"     nvme id-ctrl "$c" -H
    run "06_${s}_smart-log"   nvme smart-log "$c"
    run "06_${s}_smart-log"   nvme smart-log "$c" -o json
    run "07_${s}_error-log"   nvme error-log "$c" -e 64
    run "08_${s}_smartctl"    smartctl -x "$c"
    run "09_${s}_fw-selftest" nvme fw-log "$c"
    run "09_${s}_fw-selftest" nvme self-test-log "$c"
    run "10_${s}_features"    nvme get-feature "$c" -f 0x02 -H
    run "10_${s}_features"    nvme get-feature "$c" -f 0x0c -H
    run "10_${s}_features"    nvme get-feature "$c" -f 0x0d -H
    run "10_${s}_features"    nvme sanitize-log "$c"
done
for ns in $NSS; do
    run "11_$(basename "$ns")_id-ns" nvme id-ns "$ns" -H
done
runsh 12_dmesg_boot 'dmesg -T'

# ---------- 5. partition layout (read-only) ----------
step "partition layout"
for ns in $NSS; do
    s=$(basename "$ns")
    run "13_${s}_layout" fdisk -l "$ns"
    run "13_${s}_layout" sgdisk -p "$ns"
    run "13_${s}_layout" sgdisk -v "$ns"
    run "13_${s}_layout" wipefs --no-act "$ns"
    runsh "13_${s}_layout" "dd if=$ns bs=512 count=34 status=none | od -A x -t x1z | head -120"
done
run 13_lsblk_f lsblk -f

# ---------- 6. EFI system partition contents (mounted read-only) ----------
step "ESP check"
mkdir -p /mnt/esp
for p in $(lsblk -rnpo NAME,PARTTYPE | awk 'tolower($2)=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1}' | grep '^/dev/nvme'); do
    if mount -o ro "$p" /mnt/esp 2>>"$OUT/14_esp.txt"; then
        runsh 14_esp "echo ESP=$p; find /mnt/esp -maxdepth 4 | head -300"
        runsh 14_esp "ls -la /mnt/esp/EFI/Microsoft/Boot/ 2>&1 | head -60"
        umount /mnt/esp
    fi
done

# ---------- 7. controller short self-test (only waits if one actually started) ----------
step "short self-test"
ST=0
for c in $CTRLS; do
    run "15_$(basename "$c")_selftest" nvme device-self-test "$c" -n 0xffffffff -s 1 && ST=1
done
if [ "$ST" = 1 ]; then
    sleep 150
    for c in $CTRLS; do run "15_$(basename "$c")_selftest" nvme self-test-log "$c"; done
    sleep 60
    for c in $CTRLS; do run "15_$(basename "$c")_selftest" nvme self-test-log "$c"; done
else
    step "self-test not supported / not started"
fi

# ---------- 8. full-surface READ test (no writes) ----------
# A read-only SSD (the one revive would erase) is copied to a USB drive labelled ALLYBACKUP
# instead, if one is connected: that copy reads the whole surface too.
declare -A BKS
RO_SNS=" "
for c in $CTRLS; do
    cw=$(cw_of "$c")
    [ -n "$cw" ] && [ $(( cw & 8 )) -ne 0 ] && RO_SNS+="$(idf "$c" sn) "
done
if backup_mount; then
    step "backup drive $BK_LABEL mounted ($BK_FS, $(( $(bk_free) / 1000000000 )) GB free)"
elif [ -n "$BK_NOTE" ]; then
    step "backup drive: $BK_NOTE"
fi
for ns in $NSS; do
    s=$(basename "$ns"); sn=$(idf "$ns" sn)
    if [ -n "$sn" ] && [[ $RO_SNS == *" $sn "* ]]; then
        if [ "$BK_OK" = 1 ]; then
            step "backup $ns to $BK_LABEL"
            warn "Copying the read-only SSD $ns to $BK_LABEL. Can take 1-3 hours. Do not unplug anything."
            backup_ns "$ns" "$OUT/17_${s}_read.txt"; brc=$?
            BKS[$sn]=$BK_RES
            step "backup $ns: rc=$brc $BK_RES"
            [ $brc -ne 2 ] && continue      # 2 = cannot back up here (space, FAT32) -> plain read test
        elif [ -n "$BK_NOTE" ]; then
            BKS[$sn]="not made: $BK_NOTE"
        fi
    fi
    step "full read test $ns (deadline ${READ_DEADLINE}s)"
    say "Reading the whole SSD $ns (read-only). This can take 10-45 minutes."
    size=$(blockdev --getsize64 "$ns" 2>/dev/null || echo 0)
    r0=$(blk_sectors "$ns" 3)
    if command -v ddrescue >/dev/null; then
        ddrescue -f -n -N "$ns" /dev/null "$OUT/17_${s}_read.map" >>"$OUT/17_${s}_read.txt" 2>&1 &
    else
        dd if="$ns" of=/dev/null bs=4M conv=noerror status=progress >>"$OUT/17_${s}_read.txt" 2>&1 &
    fi
    pid=$!
    t0=$(date +%s)
    while kill -0 "$pid" 2>/dev/null; do
        sleep 5; sync
        el=$(( $(date +%s) - t0 ))
        cur=$(blk_sectors "$ns" 3)
        [ -n "$cur" ] && [ -n "$r0" ] && progress "Reading" $(( (cur - r0) * 512 )) "$size" 0 "$el" GB
        if [ "$el" -gt "$READ_DEADLINE" ]; then
            step "READ DEADLINE HIT on $ns - stopping read"
            kill "$pid" 2>/dev/null; sleep 5; kill -9 "$pid" 2>/dev/null
            break
        fi
    done
    wait "$pid" 2>/dev/null; rc=$?
    step "read $ns finished rc=$rc after $(( $(date +%s) - t0 ))s"
done

# ---------- 9. post-test health ----------
step "post-test smart + logs"
for c in $CTRLS; do
    s=$(basename "$c")
    run "18_${s}_smart-final" nvme smart-log "$c"
    run "18_${s}_smart-final" nvme error-log "$c" -e 64
    run "18_${s}_smart-final" smartctl -x "$c"
done
runsh 19_dmesg_final 'dmesg -T'
runsh 19_dmesg_final_filtered "dmesg -T | grep -Ei 'nvme|I/O error|blk_update|medium|timeout|reset|aer|pcie|critical'"

# ---------- 10. summary, ready-made revive config, public report ----------
step "summary"
read_tail() { tr '\r' '\n' <"$1" 2>/dev/null | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' | tail -n "$2"; }
TABLE=""; HINT=""; RO_N=0; RO_SN=""; RO_MN=""; RO_FR=""; MDTAB=""
for c in $CTRLS; do
    sn=$(idf "$c" sn); mn=$(idf "$c" mn); fr=$(idf "$c" fr); cw=$(cw_of "$c")
    by=$(( $(cat "/sys/block/$(basename "$c")n1/size" 2>/dev/null || echo 0) * 512 ))
    if [ "$by" -ge 1000000000 ]; then gb="$(( by / 1000000000 )) GB"; else gb="$(( by / 1000000 )) MB"; fi
    TABLE+="$(printf '%-8s %-34s sn=%-22s fw=%-10s critical_warning=%s (%s)' "$(basename "$c")" "$mn" "$sn" "$fr" "${cw:-?}" "$(cw_text "$cw")")
"
    MDTAB+="| $(basename "$c") | $mn | $sn | $fr | $gb | ${cw:-?} ($(cw_text "$cw")) |
"
    if [ -n "$cw" ] && [ $(( cw & 8 )) -ne 0 ]; then
        RO_N=$(( RO_N + 1 )); RO_SN=$sn; RO_MN=$mn; RO_FR=$fr
        HINT+="
* $mn (sn $sn) is in READ-ONLY mode. Its data can still be read.
  Backup: ${BKS[${sn:-?}]:-none. To keep your files, connect a USB drive labelled $BK_LABEL (exFAT, bigger than the SSD) and boot the stick again.}
"
    fi
done
MM=$(cfg_get MODEL_MATCH); [ -z "$MM" ] && MM=MZVMA
RO_OK=0                                   # does the read-only SSD pass the model guard?
if [ "$RO_N" -eq 1 ]; then
    [ "$MM" = ANY ] && RO_OK=1
    case $RO_MN in *"$MM"*) RO_OK=1 ;; esac
fi
rm -f "$BASE/ally-ssd.conf.revive"
if [ "$RO_N" -eq 1 ]; then
    {
        echo "# ally-ssd-revive configuration, prepared by diag_$n on $(date '+%F %T') for the READ-ONLY SSD"
        echo "#   $RO_MN  sn=$RO_SN  fw=$RO_FR"
        echo "# To arm the revive (ERASES ALL DATA on that SSD), on the $LOG_LABEL partition:"
        echo "#   1. delete ally-ssd.conf   2. rename this file to ally-ssd.conf   3. boot the stick twice"
        echo "# A phone does it too: plug the stick into it over USB-C and use its Files app."
        echo "MODE=revive"
        echo "TARGET_SN=$RO_SN"
        if [ "$RO_OK" = 0 ]; then
            echo "# The model '$RO_MN' has not been tested with this toolkit (tested: MZVMA = Samsung BM9H1)."
            echo "# The revive stops at the model check. To try anyway, change the next line to MODEL_MATCH=ANY"
        fi
        echo "MODEL_MATCH=$MM"
    } >"$BASE/ally-ssd.conf.revive"
    HINT+="  To try the revive (ERASES ALL DATA on this SSD): choose it in the menu on the screen after
  diagnostics, or on the $LOG_LABEL partition delete ally-ssd.conf and rename ally-ssd.conf.revive
  to ally-ssd.conf (a phone can do it), then boot twice.
"
    [ "$RO_OK" = 0 ] && HINT+="  This model is not tested - see the note in ally-ssd.conf.revive.
"
elif [ "$RO_N" -gt 1 ]; then
    HINT+="  More than one SSD is read-only: set MODE=revive and TARGET_SN=<serial> in ally-ssd.conf by hand.
"
fi
[ "$RO_N" -eq 0 ] && HINT="
No NVMe drive reports read-only mode (critical_warning bit 3). The revive is meant for that case only."
{
    echo "SSD DIAG SUMMARY - ally-ssd-revive $TOOLKIT_VERSION  (RTC: $(date '+%F %T'))"
    echo
    printf '%s' "${TABLE:-no NVMe controllers found
}"
    echo "$HINT"
    echo
    nvme list 2>&1; echo
    for c in $CTRLS; do
        s=$(basename "$c")
        echo "== $c smart-log (start / final)"
        grep -Ei 'critical_warning|available_spare|percentage_used|media_errors|num_err_log_entries|unsafe_shutdowns|power_on_hours|power_cycles|data_units_written|^temperature' "$OUT/06_${s}_smart-log.txt"
        echo "--"
        grep -Ei 'critical_warning|available_spare|percentage_used|media_errors|num_err_log_entries|unsafe_shutdowns|power_on_hours|power_cycles|data_units_written|^temperature' "$OUT/18_${s}_smart-final.txt"
        echo "== $c smartctl verdict"
        grep -Ei 'overall-health|Critical Warning' "$OUT/18_${s}_smart-final.txt"
    done
    for ns in $NSS; do
        echo "== $ns read test (last lines)"
        read_tail "$OUT/17_$(basename "$ns")_read.txt" 12
    done
    for k in "${!BKS[@]}"; do echo "== backup sn=$k: ${BKS[$k]}"; done
    echo "== dmesg error-ish lines: $(dmesg | grep -ciE 'I/O error|blk_update|medium error|timeout|reset controller|aer')"
    echo; cat "$PROG"
} >"$OUT/00_SUMMARY.txt" 2>&1

# Public report: no logs, only key facts; every serial number masked by write_report.
{
    echo "### ally-ssd-revive diag report"
    echo
    echo "- toolkit: $TOOLKIT_VERSION"
    echo "- device: $(device_line)"
    echo "- kernel: $(uname -r)"
    echo
    echo "| ctrl | model | serial | firmware | size | critical_warning |"
    echo "|---|---|---|---|---|---|"
    printf '%s' "$MDTAB"
    for c in $CTRLS; do
        echo
        echo "**SMART $(basename "$c")** (end of diag)"
        echo '```text'
        smart_key "$c"
        echo '```'
    done
    for ns in $NSS; do
        echo
        echo "**Read test $(basename "$ns")**"
        echo '```text'
        read_tail "$OUT/17_$(basename "$ns")_read.txt" 4
        echo '```'
    done
    for k in "${!BKS[@]}"; do echo; echo "- backup of $k: ${BKS[$k]}"; done
    echo
    echo "_Serial numbers are masked. Report form: ${REPORT_URL}_"
} | write_report "$OUT/REPORT_public.md"
sync


# ---------- 11. on-screen menu (gamepad / volume buttons / keyboard) ----------
plain_end() {
    if [ "$RO_N" -gt 0 ]; then warn "DIAGNOSTICS DONE - READ-ONLY SSD FOUND. Logs: $LOG_LABEL/diag_$n/00_SUMMARY.txt"
    else ok "DIAGNOSTICS DONE. Logs: $LOG_LABEL/diag_$n/00_SUMMARY.txt"; fi
    printf '%s' "$TABLE"
    echo "$HINT"
    echo "Report for GitHub (serials hidden): $LOG_LABEL/diag_$n/REPORT_public.md"
    echo "Powering off in 60 s. When the screen goes dark you can unplug the stick."
    pause 60
}
ro_ns() { local b; for b in $NSS; do [ "$(idf "$b" sn)" = "$RO_SN" ] && { echo "$b"; return 0; }; done; return 1; }
menu_backup() {
    local ns brc
    if ! backup_mount; then
        bad "${BK_NOTE:-No USB drive labelled $BK_LABEL found}. Connect it (exFAT, bigger than the SSD) and choose the copy again."
        pause 10; return
    fi
    ns=$(ro_ns) || { bad "The read-only SSD is gone (sn $(mask_sn "$RO_SN"))."; pause 10; return; }
    step "backup $ns to $BK_LABEL (from the menu)"
    warn "Copying the read-only SSD to $BK_LABEL. Can take 1-3 hours. Do not unplug anything."
    backup_ns "$ns" "$OUT/19_$(basename "$ns")_backup_menu.txt"; brc=$?
    BKS[$RO_SN]=$BK_RES
    step "backup $ns: rc=$brc $BK_RES"
    if [ "$brc" -ne 0 ]; then bad "Copy not complete: $BK_RES"; pause 10; fi
}
MENU="$(dirname "$0")/menu.py"
MENU_TIMEOUT=600; [ "$FAST" = 1 ] && MENU_TIMEOUT=25
step "DONE - menu"
if ! command -v python3 >/dev/null || [ ! -f "$MENU" ]; then
    step "no python3/menu.py - plain summary"; plain_end; poweroff_now
fi
while :; do
    args=(--title "ALLY SSD REVIVE $TOOLKIT_VERSION - diagnostics done" --summary "$OUT/00_SUMMARY.txt" --timeout "$MENU_TIMEOUT" --log "$OUT/20_menu.txt")
    for c in $CTRLS; do
        cw=$(cw_of "$c")
        args+=(--info "$( [ -n "$cw" ] && [ $(( cw & 8 )) -ne 0 ] && printf '~' )$(basename "$c"): $(idf "$c" mn)  sn $(mask_sn "$(idf "$c" sn)")  - $(cw_text "$cw")")
    done
    args+=(--info "")
    if [ "$RO_N" -eq 1 ]; then
        args+=(--info "~The read-only SSD can still be read. The revive ERASES it.")
        case ${BKS[$RO_SN]:-} in
            complete*|already*) args+=(--info "+Backup on $BK_LABEL: ${BKS[$RO_SN]}") ;;
            "") args+=(--info "~No backup. To keep your files: connect a USB drive labelled $BK_LABEL (exFAT, bigger than the SSD), then Copy.") ;;
            *) args+=(--info "!Backup: ${BKS[$RO_SN]}") ;;
        esac
        args+=(--item "11:Copy the SSD to $BK_LABEL")
        if [ "$RO_OK" = 1 ]; then
            args+=(--item "12:!ERASE + REVIVE $RO_MN (sn $(mask_sn "$RO_SN"))"
                   --confirm "!ALL DATA on $RO_MN (sn $(mask_sn "$RO_SN")) WILL BE ERASED."
                   --confirm "Then: sanitize block erase, power-off, and on the next boot 2-6 h of write tests."
                   --confirm "Keep the charger connected. Boot the stick again after it powers off.")
            case ${BKS[$RO_SN]:-} in complete*|already*) ;; *) args+=(--confirm "!There is NO backup of this SSD.") ;; esac
        else
            args+=(--info "~Revive not offered: model not tested (MODEL_MATCH=$MM). See ally-ssd.conf.revive.")
        fi
    elif [ "$RO_N" -gt 1 ]; then
        args+=(--info "~Several SSDs are read-only: arm the revive in ally-ssd.conf (TARGET_SN).")
    else
        args+=(--info "+No SSD is in read-only mode - the revive is not needed.")
    fi
    args+=(--item "0:Show the full summary" --item "10:Power off")
    python3 "$MENU" main "${args[@]}"; rc=$?
    step "menu: rc=$rc"
    case $rc in
        11) menu_backup ;;
        12) if cp "$BASE/ally-ssd.conf.revive" "$CFG" && sync; then
                step "revive armed from the on-screen menu for sn $RO_SN (ally-ssd.conf now MODE=revive)"
                exec bash "$(dirname "$0")/revive.sh"
            fi
            bad "Cannot write $CFG - the revive was NOT started. Nothing was erased."
            pause 10 ;;
        10|13) break ;;
        *) step "menu failed - plain summary"; plain_end; break ;;
    esac
done
ok "Powering off. When the screen goes dark you can unplug the stick."
pause 3
poweroff_now
