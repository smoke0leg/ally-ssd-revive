# Changelog

## v1.1.0 - 2026-12-09

No PC, no data loss, readable screen.

- **Backup with nothing to set up.** Connect a USB drive labelled `ALLYBACKUP` (exFAT, bigger than the SSD) and the read-only SSD is copied to `ALLYBACKUP\ally-ssd-backup\<model>_<serial>\disk.vhd` with `ddrescue`.
  - The copy is a raw image plus a VHD footer, so Windows opens it with a double-click, and BitLocker asks for the recovery key.
  - An interrupted copy resumes at the next boot, and a finished copy is reused.
  - With the drive connected, revive never erases before the copy is complete. If the drive is too small, read-only or FAT32, revive stops with nothing erased.
  - Without the drive, nothing changes.
- **Arm the revive without a PC.** Diagnostics write `ally-ssd.conf.revive` for the read-only SSD (MODE=revive, TARGET_SN filled in, model guard kept). Delete `ally-ssd.conf` and rename that file, which a phone can do over USB-C.
- **Readable screen.** The console uses a large font, shows coloured status lines, and has no screen blanking (`consoleblank=0`). Full read, backup, erase, full-disk write and verify show a progress bar with the time left.
- **Public report.** `REPORT_public.md` in every `diag_N` and `revive_N` holds the device, SSD model and firmware, SMART key fields, the read test, the backup and the verdict. All NVMe and machine serial numbers are masked (`S7********56`).
- CI: the e2e test now has eight scenarios. They cover:
  - a target that reports read-only;
  - a real exFAT backup drive (the VHD must match the target byte for byte, with a footer cross-checked against `qemu-img`);
  - a too-small backup drive, which must stop the revive before the erase;
  - the generated config, renamed the way a user would;
  - no serials in the public reports.
- Donations: Sponsor button (`.github/FUNDING.yml`) with a PayPal link, a badge and a "Support the project" section in both READMEs.

## v1.0.0 - 2026-12-08

First public release, based on the scripts that revived a real ROG Xbox Ally X SSD (see [case study](docs/case-study.md)).

- Bootable USB image based on SystemRescue 13.03 (pinned by SHA-256), with an `ALLYLOGS` partition for the config and the logs.
- `diag`: read-only NVMe diagnostics. Covers SMART, the error log, a self-test, the partition layout, the ESP and a full-surface read, and ends with a summary that tells you how to arm the revive.
- `revive`: a two-boot state machine. Boot 1 runs a sanitize block erase and a cold power cycle. Boot 2 runs a write ladder with HMB off, a full-disk AES-CTR write and verify, and a write ladder with HMB on, then gives the verdict.
- Safety: read-only by default, armed by serial number, model guard, the target is looked up by serial (never by device name), and the config file is parsed, never executed.
- Boot menu entries to force diagnostics or turn the toolkit off.
- CI: ShellCheck, an image build, and a QEMU end-to-end test with a decoy NVMe drive and seven scenarios.
