# shellcheck shell=bash
# shellcheck disable=SC2034  # TOOLKIT_VERSION etc. are used by the scripts that source this file
# ally-ssd-revive :: shared helpers, sourced by autorun, diag.sh and revive.sh.
# Runs inside SystemRescue (Arch Linux based live system) as root.

export LC_ALL=C
TOOLKIT_VERSION="@VERSION@"
BOOTMNT=/run/archiso/bootmnt          # where SystemRescue mounts the USB boot partition
TKDIR="$BOOTMNT/ally-ssd"             # this toolkit on the USB stick
LOG_LABEL=ALLYLOGS                    # FAT32 partition for logs + ally-ssd.conf
LOGMNT=/mnt/allylogs
CMDLINE=$(cat /proc/cmdline 2>/dev/null)
BASE=""
CFG=""

# allyssd.fast=1 on the kernel command line shortens on-screen pauses (used by CI tests).
FAST=0
case " $CMDLINE " in *" allyssd.fast=1 "*) FAST=1 ;; esac
pause() { if [ "$FAST" = 1 ]; then sleep 2; else sleep "$1"; fi; }

say() {
    echo
    echo "=================================================================="
    echo "  $*"
    echo "=================================================================="
}

# Mount the log partition (label ALLYLOGS). Falls back to the boot partition itself
# (e.g. a stick written with Rufus from the official ISO). Never uses an NVMe device.
mount_logs() {
    local dev="/dev/disk/by-label/$LOG_LABEL" _
    BASE=""
    for _ in $(seq 1 30); do [ -e "$dev" ] && break; sleep 1; done
    mkdir -p "$LOGMNT"
    if [ -e "$dev" ] && ! readlink -f "$dev" | grep -q '^/dev/nvme'; then
        mountpoint -q "$LOGMNT" || mount -o rw "$dev" "$LOGMNT"
        mountpoint -q "$LOGMNT" && BASE=$LOGMNT
    fi
    if [ -z "$BASE" ] && mountpoint -q "$BOOTMNT" && ! findmnt -no SOURCE "$BOOTMNT" | grep -q '^/dev/nvme'; then
        mount -o remount,rw "$BOOTMNT" 2>/dev/null && BASE=$BOOTMNT
    fi
    [ -n "$BASE" ] || return 1
    CFG="$BASE/ally-ssd.conf"
    if [ ! -f "$CFG" ] && [ -f "$TKDIR/ally-ssd.conf" ]; then
        cp "$TKDIR/ally-ssd.conf" "$CFG" 2>/dev/null
    fi
    return 0
}

# cfg_get KEY -> value of KEY=value in ally-ssd.conf (last one wins).
# The file is parsed, never executed. Handles CRLF, UTF-8 BOM, quotes and # comments.
cfg_get() {
    [ -n "$CFG" ] && [ -f "$CFG" ] || return 0
    sed -e 's/\r$//' -e '1s/^\xEF\xBB\xBF//' "$CFG" \
        | sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" \
        | sed -e 's/^#.*$//' -e 's/[[:space:]]#.*$//' -e 's/[[:space:]]*$//' \
              -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/" \
        | tail -n 1
}

# cmdline_get KEY -> value of KEY=value on the kernel command line
cmdline_get() {
    local a
    for a in $CMDLINE; do
        case $a in "$1="*) echo "${a#*=}" ;; esac
    done | tail -n 1
}

# idf <device> <field> -> trimmed field (sn, mn, fr, ...) from 'nvme id-ctrl'
idf() {
    timeout 60 nvme id-ctrl "$1" 2>/dev/null \
        | sed -n "s/^$2[[:space:]]*:[[:space:]]*//p" | sed 's/[[:space:]]*$//' | head -n 1
}

nvme_ctrls() { local c; for c in /dev/nvme*; do [[ $c =~ ^/dev/nvme[0-9]+$ ]] && [ -c "$c" ] && echo "$c"; done; }
nvme_nss()   { local b; for b in /dev/nvme*; do [[ $b =~ ^/dev/nvme[0-9]+n[0-9]+$ ]] && [ -b "$b" ] && echo "$b"; done; }

# critical_warning of a controller (decimal), empty if unreadable
cw_of() {
    timeout 90 nvme smart-log "$1" -o json 2>/dev/null \
        | grep -oE '"critical_warning"[[:space:]]*:[[:space:]]*[0-9]+' | head -n 1 | grep -oE '[0-9]+$'
}

# Human-readable meaning of NVMe SMART critical_warning bits
cw_text() {
    local v=$1 t=""
    [ -z "$v" ] && { echo "unreadable"; return; }
    [ "$v" -eq 0 ] && { echo "OK"; return; }
    [ $(( v & 1 )) -ne 0 ]  && t="$t spare-below-threshold"
    [ $(( v & 2 )) -ne 0 ]  && t="$t temperature"
    [ $(( v & 4 )) -ne 0 ]  && t="$t reliability-degraded"
    [ $(( v & 8 )) -ne 0 ]  && t="$t READ-ONLY"
    [ $(( v & 16 )) -ne 0 ] && t="$t volatile-backup-failed"
    [ $(( v & 32 )) -ne 0 ] && t="$t pmr-read-only"
    echo "${t# }"
}

# Disable NVMe link/device power saving for controllers probed from now on.
runtime_nvme_params() {
    echo 0   > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null
    echo 255 > /sys/module/nvme_core/parameters/io_timeout 2>/dev/null
    echo performance > /sys/module/pcie_aspm/parameters/policy 2>/dev/null
    return 0
}

poweroff_now() {
    sync
    [ "$BASE" = "$LOGMNT" ] && umount "$LOGMNT" 2>/dev/null
    sync
    systemctl poweroff --no-block 2>/dev/null || poweroff -f
    sleep 240
    echo 1 > /proc/sys/kernel/sysrq; echo o > /proc/sysrq-trigger
    exit 0
}
