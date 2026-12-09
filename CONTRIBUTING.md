# Contributing

## The most useful contribution: your result

Ran the stick on your device? Open a [result report](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml). Do it whether it worked or not. Failures are just as valuable: they show which drives can't be saved this way.

## Code

The scripts run as root on a live system and can erase a drive. Changes are held to that standard:

1. **Diagnostics must stay read-only.** Nothing in `diag.sh` may write to an NVMe device.
2. **Revive must stay armed by serial.** It must never fall back to a device name (`/dev/nvme0`), and it must re-resolve the target after anything that can renumber devices.
3. **Every path ends in a clean power-off.** Don't add code that leaves the handheld waiting forever. The user has no keyboard, and the only way out would be a forced power-off.
4. **Log first, act second.** Use `step`/`run`/`runsh` so that every action and its exit code lands on the USB stick.

Before you open a PR:

```bash
shellcheck -x -S warning usb/autorun/autorun usb/ally-ssd/*.sh build/*.sh test/*.sh
build/build-image.sh dev && test/e2e.sh dist/ally-ssd-revive-dev.img
```

CI runs both, including the QEMU end-to-end test with a decoy NVMe drive. A PR that changes revive behaviour should add or update a scenario in `test/e2e.sh`.

## Releases

Push a tag `vX.Y.Z`. The workflow builds the Debian live image (`build/rootfs.sh` + `build/build-image.sh`), runs the end-to-end test with Secure Boot on, and publishes `.img.xz`, `SHA256SUMS` and the release notes.
