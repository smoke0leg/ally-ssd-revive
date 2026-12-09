# shellcheck shell=bash
# shellcheck disable=SC2034  # TOOLKIT_VERSION etc. are used by the scripts that source this file
# ally-ssd-revive :: shared helpers, sourced by autorun, diag.sh and revive.sh.
# Runs as root inside the image's Debian 13 live system (or SystemRescue, for a hand-made stick).

export LC_ALL=C
TOOLKIT_VERSION="@VERSION@"
if [ -d /run/live/medium ]; then
    BOOTMNT=/run/live/medium          # Debian live-boot: the USB boot partition
else
    BOOTMNT=/run/archiso/bootmnt      # SystemRescue
fi
TKDIR="$BOOTMNT/ally-ssd"             # this toolkit on the USB stick
LOG_LABEL=ALLYLOGS                    # FAT32 partition for logs + ally-ssd.conf
LOGMNT=/mnt/allylogs
BK_LABEL=ALLYBACKUP                   # optional USB drive: if present, the SSD is copied there first
BKMNT=/mnt/allybackup
BACKUP_DEADLINE=36000                 # seconds per backup run (resumes at the next boot)
VHD_MAX=$(( 2040 * 1073741824 ))      # largest disk a .vhd can describe (2040 GiB)
REPORT_URL="https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml"
CMDLINE=$(cat /proc/cmdline 2>/dev/null)
BASE=""
CFG=""

# allyssd.fast=1 on the kernel command line shortens on-screen pauses (used by CI tests).
FAST=0
case " $CMDLINE " in *" allyssd.fast=1 "*) FAST=1 ;; esac
pause() { if [ "$FAST" = 1 ]; then sleep 2; else sleep "$1"; fi; }

# ---------- screen ----------
C_RED=$'\e[1;31m'; C_GRN=$'\e[1;32m'; C_YEL=$'\e[1;33m'; C_OFF=$'\e[0m'
PROG_ACTIVE=0

# Big console font (readable on a 7" 1080p screen) and no console blanking during long runs.
ui_init() {
    local f err=""
    UI_FONT=""
    # fbcon takes over a VT only once a visible character is printed on it (deferred take-over;
    # blanks and newlines don't count). Until then the VT is a dummy console and setfont fails.
    printf 'ally-ssd-revive\n' >/dev/tty1 2>/dev/null; sleep 1
    # Debian (console-setup-linux) names first, then SystemRescue (kbd) names
    for f in Uni2-TerminusBold32x16 Lat15-TerminusBold32x16 ter-v32b ter-v32n latarcyrheb-sun32 solar24x32 sun12x22; do
        err=$(setfont -C /dev/tty1 "$f" 2>&1) && { UI_FONT=$f; break; }
        err=$(setfont "$f" 2>&1) && { UI_FONT=$f; break; }
    done
    [ -n "$UI_FONT" ] || UI_FONT="default (setfont: $(echo "$err" | head -n 1))"
    export UI_FONT
    setterm --blank 0 --powerdown 0 >/dev/tty1 2>/dev/null
    return 0
}

prog_end() { if [ "$PROG_ACTIVE" = 1 ]; then echo; PROG_ACTIVE=0; fi; }

say() { # say <text...>; colour from SAY_C (see ok / warn / bad)
    prog_end
    echo
    echo "${SAY_C:-}=================================================================="
    echo "  $*"
    echo "==================================================================${SAY_C:+$C_OFF}"
}
ok()   { SAY_C=$C_GRN say "$@"; }
warn() { SAY_C=$C_YEL say "$@"; }
bad()  { SAY_C=$C_RED say "$@"; }

hms() { printf '%d:%02d' $(( $1 / 3600 )) $(( $1 % 3600 / 60 )); }

# progress <label> <done> <total> <done_at_start> <elapsed_s> [GB]
# One self-overwriting line: bar, percent, amount, time left (from this run's speed).
progress() {
    local lbl=$1 d=$2 t=$3 d0=$4 el=$5 unit=${6:-} pct=0 eta="--:--" w=30 fill amt=""
    [ "$t" -gt 0 ] 2>/dev/null || return 0
    [ "$d" -gt "$t" ] && d=$t
    [ "$d" -lt 0 ] && d=0
    pct=$(( d * 100 / t ))
    if [ "$el" -ge 10 ] && [ $(( d - d0 )) -gt 0 ] && [ "$d" -lt "$t" ]; then
        eta=$(hms $(( (t - d) * el / (d - d0) )))
    fi
    fill=$(( pct * w / 100 ))
    [ "$unit" = GB ] && amt="  $(( d / 1000000000 ))/$(( t / 1000000000 )) GB"
    printf '\r  %s [%s%s] %3d%%%s  left %s  ' "$lbl" \
        "$(printf '%*s' "$fill" '' | tr ' ' '#')" "$(printf '%*s' $(( w - fill )) '' | tr ' ' '.')" \
        "$pct" "$amt" "$eta"
    PROG_ACTIVE=1
}

# ---------- logs + config ----------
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

# ---------- NVMe ----------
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

# Key SMART fields of a controller, one "name : value" per line (for summaries and reports)
smart_key() {
    timeout 90 nvme smart-log "$1" 2>/dev/null \
        | grep -Ei '^(critical_warning|temperature|available_spare|percentage_used|data_units_read|data_units_written|power_cycles|power_on_hours|unsafe_shutdowns|media_errors|num_err_log_entries)[[:space:]]' \
        | sed 's/[[:space:]]\+:[[:space:]]*/ : /'
}

# sectors read (field 3) or written (field 7) so far on a block device
blk_sectors() { awk -v f="$2" '{print $f}' "/sys/block/${1##*/}/stat" 2>/dev/null; }

# Disable NVMe link/device power saving for controllers probed from now on.
# Secure Boot state from the UEFI variable (attributes: 4 bytes, then the value) and kernel lockdown
sb_state() {
    local f=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c v
    [ -d /sys/firmware/efi ] || { echo "disabled (legacy BIOS boot)"; return 0; }
    [ -r "$f" ] || { echo "disabled (firmware has no SecureBoot variable)"; return 0; }
    v=$(od -An -t u1 -j 4 -N 1 "$f" 2>/dev/null | tr -d ' ')
    case $v in 1) echo enabled ;; 0) echo disabled ;; *) echo "unknown ($v)" ;; esac
}
lockdown_state() { sed -n 's/.*\[\(.*\)\].*/\1/p' /sys/kernel/security/lockdown 2>/dev/null; }

runtime_nvme_params() {
    echo 0   > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null
    echo 255 > /sys/module/nvme_core/parameters/io_timeout 2>/dev/null
    echo performance > /sys/module/pcie_aspm/parameters/policy 2>/dev/null
    return 0
}

# ---------- public report (serial numbers masked) ----------
mask_sn() { # S7A1B2C3D4 -> S7******D4
    local s=$1 n=${#1}
    if [ "$n" -le 4 ]; then echo "****"; return; fi
    printf '%s%s%s\n' "${s:0:2}" "$(printf '%*s' $(( n - 4 )) '' | tr ' ' '*')" "${s: -2}"
}

# Serials that must never appear in a public report: every NVMe drive + the machine itself.
private_ids() {
    local c
    for c in $(nvme_ctrls); do idf "$c" sn; done
    dmidecode -s system-serial-number 2>/dev/null
    dmidecode -s baseboard-serial-number 2>/dev/null
    dmidecode -s chassis-serial-number 2>/dev/null
    dmidecode -s system-uuid 2>/dev/null
}

# write_report <file> : stdin (markdown) -> <file>, with every private id replaced by its mask
write_report() {
    local txt id
    txt=$(cat)
    while read -r id; do
        [ "${#id}" -ge 4 ] || continue
        case $id in *[[:space:]]*) continue ;; esac   # placeholders like "Not Specified"
        txt=${txt//"$id"/$(mask_sn "$id")}
    done < <(private_ids | tr -d '\r' | sort -u)
    printf '%s\n' "$txt" >"$1"
}

device_line() {
    echo "$(dmidecode -s system-product-name 2>/dev/null | head -n 1) / BIOS $(dmidecode -s bios-version 2>/dev/null | head -n 1)"
}

# ---------- optional backup to a USB drive labelled ALLYBACKUP ----------
# The whole SSD is copied with ddrescue (resumable map file) into
#   ALLYBACKUP/ally-ssd-backup/<model>_<serial>/disk.vhd
# disk.vhd is the raw disk plus a 512-byte VHD footer, so Windows opens it with a double-click.
BK_OK=0; BK_NOTE=""; BK_FS=""; BK_RES=""; BK_DIR=""

# backup_mount -> 0 if a USB partition labelled ALLYBACKUP is mounted read-write at $BKMNT.
# Not present -> 1 with BK_NOTE empty. Present but unusable -> 1 with the reason in BK_NOTE.
backup_mount() {
    local dev="/dev/disk/by-label/$BK_LABEL" real
    BK_OK=0; BK_NOTE=""
    udevadm settle -t 10 2>/dev/null
    [ -e "$dev" ] || return 1
    real=$(readlink -f "$dev")
    case $real in /dev/nvme*) BK_NOTE="$BK_LABEL is a partition of an internal NVMe drive - only USB drives are used"; return 1 ;; esac
    BK_FS=$(blkid -o value -s TYPE "$real" 2>/dev/null)
    mkdir -p "$BKMNT"
    if ! mountpoint -q "$BKMNT"; then
        mount -o rw "$real" "$BKMNT" 2>/dev/null \
            || mount -t ntfs3 -o rw "$real" "$BKMNT" 2>/dev/null \
            || mount -t ntfs-3g -o rw "$real" "$BKMNT" 2>/dev/null
    fi
    mountpoint -q "$BKMNT" || { BK_NOTE="cannot mount $BK_LABEL (${BK_FS:-unknown filesystem}) - format it as exFAT"; return 1; }
    if ! touch "$BKMNT/.ally-write-test" 2>/dev/null; then
        umount "$BKMNT" 2>/dev/null
        BK_NOTE="$BK_LABEL ($BK_FS) is read-only - if it is NTFS, turn off Windows Fast Startup or format it as exFAT"
        return 1
    fi
    rm -f "$BKMNT/.ally-write-test"
    BK_OK=1
    return 0
}

bk_free() { df -B1 --output=avail "$BKMNT" 2>/dev/null | tail -n 1 | tr -dc 0-9; }

# map_sum <ddrescue map> <+|bad> -> bytes in blocks finished OK (+) or not finished (bad)
map_sum() {
    local pos sz st t=0
    [ -f "$1" ] || { echo 0; return; }
    while read -r pos sz st _; do
        case $pos in 0x*) ;; *) continue ;; esac
        case $sz in 0x*) ;; *) continue ;; esac   # skips the "current position / status" line
        if [ "$2" = "+" ]; then [ "$st" = "+" ] && t=$(( t + sz ))
        else [ "$st" != "+" ] && t=$(( t + sz )); fi
    done < <(tr -d '\r' <"$1")
    echo "$t"
}

# vhd_footer <disk bytes> -> 512-byte fixed-VHD footer on stdout (VHD spec 1.0, creator "win ")
vhd_footer() {
    local size=$1 ts secs spt heads cth cyl h="" i sum=0 b
    ts=$(( $(date +%s) - 946684800 ))
    secs=$(( size / 512 ))
    [ "$secs" -gt $(( 65535 * 16 * 255 )) ] && secs=$(( 65535 * 16 * 255 ))
    if [ "$secs" -ge $(( 65535 * 16 * 63 )) ]; then
        spt=255; heads=16; cth=$(( secs / spt ))
    else
        spt=17; cth=$(( secs / spt ))
        heads=$(( (cth + 1023) / 1024 )); [ "$heads" -lt 4 ] && heads=4
        if [ "$cth" -ge $(( heads * 1024 )) ] || [ "$heads" -gt 16 ]; then spt=31; heads=16; cth=$(( secs / spt )); fi
        if [ "$cth" -ge $(( heads * 1024 )) ]; then spt=63; heads=16; cth=$(( secs / spt )); fi
    fi
    cyl=$(( cth / heads ))
    h+=636f6e6563746978                      # cookie "conectix"
    h+=0000000200010000                      # features, format version
    h+=ffffffffffffffff                      # data offset (fixed disk)
    h+=$(printf '%08x' "$ts")                # time stamp (seconds since 2000-01-01)
    h+=77696e20000a00005769326b              # creator "win ", version 10.0, host "Wi2k"
    h+=$(printf '%016x%016x' "$size" "$size")  # original size, current size
    h+=$(printf '%04x%02x%02x' "$cyl" "$heads" "$spt")
    h+=00000002                              # disk type: fixed
    h+=CHECKSUM
    h+=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')   # unique id
    h+=$(printf '%0856d' 0)                  # saved state + reserved (428 bytes)
    for (( i = 0; i < ${#h}; i += 2 )); do
        b=${h:i:2}
        [ "$b" = CH ] && { i=$(( i + 6 )); continue; }
        sum=$(( sum + 16#$b ))
    done
    h=${h/CHECKSUM/$(printf '%08x' $(( ~sum & 0xffffffff )))}
    printf '%b' "$(printf '%s' "$h" | sed 's/../\\x&/g')"
}

# backup_ns <namespace> <logfile> -> 0 complete (now or earlier), 1 interrupted/failed (resumable),
# 2 cannot be done on this drive (space, FAT32 limit). Result text in BK_RES, folder in BK_DIR.
backup_ns() {
    local ns=$1 log=$2 sn mn size img map need have avail rc pid t0 el r0 d0 cur bad final aligned
    BK_RES=""; BK_DIR=""
    sn=$(idf "$ns" sn); mn=$(idf "$ns" mn)
    size=$(blockdev --getsize64 "$ns" 2>/dev/null)
    [ -n "$sn" ] && [ "${size:-0}" -gt 0 ] || { BK_RES="cannot identify $ns"; return 1; }
    BK_DIR="$BKMNT/ally-ssd-backup/$(printf '%s_%s' "$mn" "$sn" | tr -c 'A-Za-z0-9._-' '_')"
    img="$BK_DIR/disk.img"; map="$BK_DIR/disk.map"
    mkdir -p "$BK_DIR" || { BK_RES="cannot create a folder on $BK_LABEL"; return 2; }
    if [ -f "$BK_DIR/disk.vhd" ] && [ ! -f "$BK_DIR/backup.done" ] && [ ! -f "$img" ]; then
        echo "complete (finished $(date '+%F %T')) file=disk.vhd" >"$BK_DIR/backup.done"   # power lost while finishing
    fi
    if [ -f "$BK_DIR/backup.done" ]; then
        BK_RES="already complete: $(head -n 1 "$BK_DIR/backup.done")"; return 0
    fi
    if [ "$BK_FS" = vfat ] && [ $(( size + 1048576 + 512 )) -gt 4294967295 ]; then
        BK_RES="$BK_LABEL is FAT32, which cannot hold a file over 4 GB - format it as exFAT"; return 2
    fi
    need=$(( size + 1048576 + 512 )); have=0
    [ -f "$img" ] && have=$(( $(stat -c %b "$img") * $(stat -c %B "$img") ))
    avail=$(bk_free)
    if [ $(( need - have )) -gt "${avail:-0}" ]; then
        BK_RES="not enough space on $BK_LABEL: needs $(( (need - have) / 1000000000 + 1 )) GB free, has $(( ${avail:-0} / 1000000000 )) GB"
        return 2
    fi
    d0=$(map_sum "$map" +); [ "$d0" -gt 0 ] && echo "resuming: $d0 bytes already copied" >>"$log"
    echo "### $(date '+%F %T') :: ddrescue -n $ns $img $map  (size $size)" >>"$log"
    r0=$(blk_sectors "$ns" 3); t0=$(date +%s)
    ddrescue -n "$ns" "$img" "$map" >>"$log" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep 5
        el=$(( $(date +%s) - t0 ))
        cur=$(blk_sectors "$ns" 3)
        [ -n "$cur" ] && progress "Backup" $(( d0 + (cur - r0) * 512 )) "$size" "$d0" "$el" GB
        if [ "$el" -ge "$BACKUP_DEADLINE" ]; then
            kill "$pid" 2>/dev/null; sleep 5; kill -9 "$pid" 2>/dev/null
            prog_end
            BK_RES="stopped at the time limit after $(hms "$el") - boot again to continue"; return 1
        fi
    done
    wait "$pid"; rc=$?
    prog_end
    echo "### exit=$rc after $(( $(date +%s) - t0 ))s" >>"$log"
    [ "$rc" -eq 0 ] || { BK_RES="ddrescue stopped (rc=$rc) - boot again to continue"; return 1; }
    bad=$(map_sum "$map" bad)
    final=disk.img
    if [ $(( size + 1048576 + 512 )) -le "$VHD_MAX" ]; then
        aligned=$(( (size + 1048575) / 1048576 * 1048576 ))
        if truncate -s "$aligned" "$img" && vhd_footer "$aligned" >>"$img" && sync -f "$img" && mv "$img" "$BK_DIR/disk.vhd"; then
            final=disk.vhd
        fi
    fi
    {
        echo "Backup of $mn (serial $sn), $size bytes, made by ally-ssd-revive $TOOLKIT_VERSION on $(date '+%F %T')."
        [ "$bad" -gt 0 ] && echo "WARNING: $bad bytes could not be read and are zeros in the copy."
        echo
        if [ "$final" = disk.vhd ]; then
            echo "Windows: double-click disk.vhd (or Disk Management > Action > Attach VHD)."
            echo "If the disk was encrypted with BitLocker, Windows asks for the recovery key:"
            echo "  https://account.microsoft.com/devices/recoverykey"
            echo "Copy your files, then right-click the new drive > Eject."
            echo "Linux: the first $size bytes of disk.vhd are the raw disk (losetup -P -r disk.vhd)."
        else
            echo "disk.img is a raw image of the whole disk (losetup -P -r disk.img on Linux)."
        fi
        echo
        echo "disk.map is the ddrescue map of the copy."
    } >"$BK_DIR/README.txt"
    echo "complete (finished $(date '+%F %T')) file=$final unreadable_bytes=$bad" >"$BK_DIR/backup.done"
    sync -f "$BK_DIR/backup.done"
    BK_RES="complete: $final, $(( size / 1000000000 )) GB$([ "$bad" -gt 0 ] && echo ", $bad bytes unreadable")"
    return 0
}

backup_umount() { mountpoint -q "$BKMNT" && { sync; umount "$BKMNT" 2>/dev/null; }; return 0; }

poweroff_now() {
    prog_end
    sync
    backup_umount
    [ "$BASE" = "$LOGMNT" ] && umount "$LOGMNT" 2>/dev/null
    sync
    systemctl poweroff --no-block 2>/dev/null || poweroff -f
    sleep 240
    echo 1 > /proc/sys/kernel/sysrq; echo o > /proc/sysrq-trigger
    exit 0
}
