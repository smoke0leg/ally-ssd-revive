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

Any USB stick of 4 GB or more. **Everything on the stick is erased** when you write the image.

## Use

1. Write the image, boot it on the handheld / PC (Secure Boot **off**, charger connected).
2. First boot runs **read-only diagnostics** and powers off. Read \`ALLYLOGS\\diag_1\\00_SUMMARY.txt\` on any PC.
3. Only if the SSD is in read-only mode and you want to try the revive: set \`MODE=revive\` and \`TARGET_SN=<serial>\` in \`ALLYLOGS\\ally-ssd.conf\`, boot twice.

Full guide: [README](https://github.com/${GITHUB_REPOSITORY:-OWNER/ally-ssd-revive}#readme).

## Verify

\`\`\`
$(cat SHA256SUMS)
\`\`\`

## Built from

\`\`\`
$(cat BUILDINFO.txt)
\`\`\`

SystemRescue is free software (GPL); its sources are at https://gitlab.com/systemrescue/systemrescue-sources.
This image is an unofficial derivative and is not affiliated with SystemRescue, ASUS, Microsoft or Samsung.
EOF
ls -l
