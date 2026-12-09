# Changelog

## v1.3.0 - unreleased

Boots with Secure Boot on. Tested on a ROG Xbox Ally X with Secure Boot on: the stick boots and runs the diagnostics, and the button test sees the d-pad, A/B and the volume buttons.

- **New base: a minimal Debian 13 live system instead of SystemRescue.** The image shrank from 1.4 GB to about 600 MB; a 1 GB stick is enough. The boot chain is signed: shim by Microsoft, GRUB and the kernel by Debian. Firmware that trusts Microsoft's third-party UEFI CA boots the stick with Secure Boot on. You no longer have to change BIOS settings, and BitLocker does not ask for the recovery key afterwards.
- The kernel runs in lockdown mode under Secure Boot. Everything the toolkit does (NVMe admin commands, sanitize, ddrescue, sysfs) works the same. The diagnostics log the Secure Boot and lockdown state.
- **Kernel 7.3 and AMD GPU firmware from trixie-backports**, so recent handhelds get a working screen.
- **NVMe is invisible while booting.** The NVMe driver is not in the initramfs, so no NVMe partition is probed or mounted while the system looks for the stick. The toolkit loads the driver itself, as before.
- Boot menu: new **UEFI firmware settings** entry.
- The menu after diagnostics logs every button press it receives to `diag_N\20_menu.txt`.
- Wi-Fi and Bluetooth drivers are not loaded. The image has no firmware for them, and on the Ally X the MediaTek MT7922 Bluetooth was reset hundreds of times.
- The build checks every signature (`sbverify`), every command the scripts use, and the initramfs contents. `live/packages.txt` on the stick lists every package and version.
- CI boots the image with **Secure Boot on** (OVMF with Microsoft's keys enrolled) in every scenario except the button test, which runs with it off.
- A hand-made SystemRescue stick (FAQ) still works: the scripts find their files on either system.

## v1.2.0 - unreleased

A menu on the screen, so nothing has to be renamed.

- **On-screen menu after diagnostics.** It is driven by the Ally's d-pad and A/B, by the volume buttons, or by any USB keyboard, read directly from the input devices.
  - **Copy the SSD to ALLYBACKUP**: copies the read-only SSD, for example when the backup drive was connected late.
  - **ERASE + REVIVE**: arms the revive and starts stage 1 in the same session, without a second device. It needs a 3-second hold of A on a confirmation screen that names the drive (with the serial masked) and warns when there is no backup. It is offered only for a single read-only SSD whose model passes `MODEL_MATCH`.
  - **Show the full summary**, and **Power off**, which also happens after 10 minutes without input.
  - If python3 or the menu is missing, the old end screen is shown.
- **Button test** boot entry: shows and logs every button press to `ALLYLOGS\inputtest_N.txt`, and writes nothing to any SSD. Use it if the menu does not respond to your buttons.
- Renaming `ally-ssd.conf.revive` still works, for anyone who prefers it or when the buttons don't respond.
- CI:
  - unit tests for the menu with scripted gamepad events: hold vs. tap, B, timeout, summary viewer;
  - the e2e test presses keys inside the VM through QMP: a button test scenario, the menu in diagnostics (Copy, summary, power off, no erase for an untested model), and the erase armed from the menu (a tap and B do nothing, a hold starts stage 1).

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
