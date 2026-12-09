#!/usr/bin/env bash
# Compress the built image and write checksums + release notes.
#   build/package.sh <version>   (after build/build-image.sh <version>)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(printf '%s' "${1:-dev}" | tr -c 'A-Za-z0-9._-' '-')
DIST=${DIST:-dist}
IMG="ally-ssd-revive-$VERSION.img"
[ -f "$DIST/$IMG" ] || { echo "missing $DIST/$IMG - run build/build-image.sh first" >&2; exit 1; }

cd "$DIST"
xz -T0 -6 -k -f "$IMG"
sha256sum "$IMG" "$IMG.xz" > SHA256SUMS
IMG_MB=$(( $(stat -c %s "$IMG") / 1048576 ))
XZ_MB=$(( $(stat -c %s "$IMG.xz") / 1048576 ))

cat > RELEASE_NOTES.md <<EOF
## Download

| File | Size | What it is |
|---|---|---|
| \`$IMG.xz\` | ${XZ_MB} MB | Bootable USB image (${IMG_MB} MB unpacked). Write it with **Rufus**, **balenaEtcher** or \`dd\` - no need to unpack first. |
| \`SHA256SUMS\` | | Checksums of the compressed and the raw image |

Any USB stick of 1 GB or more. **Everything on the stick is erased** when you write the image.

## Use

1. Write the image, boot it on the handheld / PC (charger connected). Secure Boot can stay **on**: the boot chain is Microsoft/Debian-signed. If your firmware still refuses the stick, turn Secure Boot off.
2. First boot runs **read-only diagnostics** and powers off. The summary is on screen and in \`ALLYLOGS\\diag_1\\00_SUMMARY.txt\`.
   Optional: a USB drive labelled \`ALLYBACKUP\` (exFAT, bigger than the SSD) gets a full copy of a read-only SSD as \`disk.vhd\`, which opens with a double-click on Windows.
3. Only if the SSD is in read-only mode and you want to try the revive: in the menu after diagnostics pick **ERASE + REVIVE** and hold A for 3 s, then boot once more for stage 2. (Or, on \`ALLYLOGS\`, delete \`ally-ssd.conf\` and rename the prepared \`ally-ssd.conf.revive\` to \`ally-ssd.conf\`, then boot twice.)

Full guide: [README](https://github.com/${GITHUB_REPOSITORY:-OWNER/ally-ssd-revive}#readme).

## Verify

\`\`\`
$(cat SHA256SUMS)
\`\`\`

## Built from

\`\`\`
$(cat BUILDINFO.txt)
\`\`\`

The image contains Debian 13 packages (listed in `live/packages.txt` on the stick); their sources are at https://snapshot.debian.org and https://sources.debian.org.
This image is unofficial and is not affiliated with Debian, ASUS, Microsoft or Samsung.
EOF
ls -l
