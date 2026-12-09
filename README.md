<p align="center">
  <img src="docs/assets/banner.svg" alt="ally-ssd-revive" width="100%">
</p>

<p align="center">
  <a href="https://github.com/smoke0leg/ally-ssd-revive/actions/workflows/build.yml"><img src="https://github.com/smoke0leg/ally-ssd-revive/actions/workflows/build.yml/badge.svg" alt="build + e2e test"></a>
  <a href="https://github.com/smoke0leg/ally-ssd-revive/releases/latest"><img src="docs/assets/badge-download.svg" alt="latest image"></a>
  <img src="docs/assets/badge-tested.svg" alt="tested on ROG Xbox Ally X">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue?style=flat" alt="MIT license"></a>
  <a href="https://paypal.me/olegiudin"><img src="docs/assets/badge-paypal.svg" alt="Donate via PayPal"></a>
</p>

<p align="center">
  <b>English</b> · <a href="README.ru.md">Русский</a>
</p>

Your handheld suddenly says **"S.M.A.R.T Test Warning"** at power-on and Windows is gone. The SSD is not worn out. Its firmware has **locked the drive in read-only mode**. **ally-ssd-revive** is a bootable USB stick that tells you exactly what happened. It can also try the one fix that actually worked on a real ROG Xbox Ally X: an NVMe **Sanitize Block Erase**, a cold power cycle, and a full-disk write and verify that proves the drive can be trusted again.

You only need the stick and a charger: no PC with a free M.2 slot, no screwdriver, no keyboard. After diagnostics a menu on the screen works with the Ally's own buttons, and any USB drive labelled `ALLYBACKUP` gets a full copy of your data before anything is erased.

<p align="center">
  <img src="docs/assets/verdict.svg" alt="Real result: VERDICT ALIVE" width="820">
</p>

---

## Contents

- [Is this your problem?](#is-this-your-problem)
- [Quick start](#quick-start)
- [How it works](#how-it-works)
- [Verdicts and what to do next](#verdicts-and-what-to-do-next)
- [Safety](#safety)
- [After a successful revive](#after-a-successful-revive)
- [FAQ](#faq)
- [Compatibility](#compatibility)
- [Build it yourself](#build-it-yourself)
- [Real case study](docs/case-study.md)

## Is this your problem?

This tool is for **one specific failure**. If most of these match, you are in the right place:

| Symptom | Where you see it |
|---|---|
| `S.M.A.R.T Test Warning` / *"SMART status BAD, backup and replace"* at power-on | BIOS / POST screen |
| Windows no longer boots, the boot list is empty or *Windows Boot Manager* does nothing | Boot menu |
| The vendor's own UEFI SSD test still says **PASS** | ASUS UEFI diagnostics |
| `critical_warning: 0x08` / *"media has been placed in read only mode"* | `smartctl -x`, `nvme smart-log` |
| Writes fail with `Attempted Write to Read Only Range` | Linux `dmesg` |
| Available spare **100%**, media errors **0**, percentage used **0–1%** | SMART |

The last line matters. A drive that is **worn out** or has **media errors** should be replaced, not revived. The diagnostics tell you which case you have.

## Quick start

**You need:** a USB stick of 1 GB or more (it will be erased), a charger, and on the Ally a USB-C stick or a USB-C adapter.

### 1. Write the image

Download `ally-ssd-revive-*.img.xz` from the [latest release](https://github.com/smoke0leg/ally-ssd-revive/releases/latest). Write it with [Rufus](https://rufus.ie) or [balenaEtcher](https://etcher.balena.io), or with `dd`/`xz -dc` on Linux and macOS. You do not need to unpack it first.

### 2. Boot it: read-only diagnostics (safe)

1. Open the BIOS. On the ROG Ally family: hold **Volume −**, press **Power**, and keep holding **Volume −** until the BIOS appears. **Secure Boot can stay on**: the stick's boot chain is signed (see the [FAQ](#faq)).
2. Boot the stick: in the BIOS, open **Boot Menu** and pick the USB stick. If the firmware refuses it, turn Secure Boot off (Advanced Mode → Security tab) and read the BitLocker note in the FAQ first.
3. Wait. The default boot entry starts by itself after 5 s. It writes **nothing** to any NVMe drive and powers off by itself after 15–50 min. Long steps show a progress bar with the time left, in a large font.

> [!TIP]
> **Want your files back?** Plug a USB drive labelled **`ALLYBACKUP`** (exFAT, bigger than the SSD) into the second USB-C port before you boot. Diagnostics then copy the read-only SSD to `ALLYBACKUP\ally-ssd-backup\...\disk.vhd`, which adds 1–3 h. On Windows, double-click `disk.vhd` to open it like a drive. If BitLocker asks, enter the [recovery key](https://account.microsoft.com/devices/recoverykey). Without that drive, nothing changes.

### 3. Read the result and pick what to do

When diagnostics finish, a menu appears. Move with the **d-pad** or the **volume buttons**, select with **A**:

| Item | What it does |
|---|---|
| Copy the SSD to ALLYBACKUP | Copies the read-only SSD to a USB drive labelled `ALLYBACKUP` (connect it first). Shown when an SSD is read-only |
| ERASE + REVIVE | Arms the revive and starts it right away. You must **hold A for 3 seconds** on a confirmation screen. Shown only for one read-only SSD whose model passes the model guard |
| Show the full summary | Scrolls through `00_SUMMARY.txt` |
| Power off | Also happens by itself after 10 minutes without a button press |

The summary is also saved to the **`ALLYLOGS`** drive as `diag_1\00_SUMMARY.txt`. You can open it on a PC, or on a phone with the stick plugged in:

```text
nvme0    SAMSUNG MZVMA1T0HCLD-00BTW         sn=S7ZZNE0X123456         fw=MXE7001Q   critical_warning=8 (READ-ONLY)

* SAMSUNG MZVMA1T0HCLD-00BTW (sn S7ZZNE0X123456) is in READ-ONLY mode. Its data can still be read.
  Backup: complete: disk.vhd, 1000 GB
  To try the revive (ERASES ALL DATA on this SSD): choose it in the menu on the screen after
  diagnostics, or on the ALLYLOGS partition delete ally-ssd.conf and rename ally-ssd.conf.revive
  to ally-ssd.conf (a phone can do it), then boot twice.
```

> [!IMPORTANT]
> A read-only drive **can still be read**. If you need anything from it, back it up **now** (see the tip above). The revive erases everything.

### 4. Arm and run the revive (destroys all data on that SSD)

Connect the charger. The simplest way: in the menu after diagnostics, pick **ERASE + REVIVE** and hold **A** for 3 seconds. Boot 1 below starts at once, in the same session.

Without the menu (or if the buttons don't respond): diagnostics also leave a ready-made **`ally-ssd.conf.revive`** next to `ally-ssd.conf`, with your serial already filled in. To arm the revive on the `ALLYLOGS` drive:

1. delete `ally-ssd.conf`;
2. rename `ally-ssd.conf.revive` to `ally-ssd.conf`.

A PC works for this, and so does a phone: plug the stick into it over USB-C and use its Files app. You can also edit `ally-ssd.conf` by hand:

```ini
MODE=revive
TARGET_SN=S7ZZNE0X123456   # the serial from YOUR diag summary
```

Then boot the stick **twice**, with the charger connected. If you armed it from the menu, boot 1 has already run, so boot once more:

| Boot | What happens | Time |
|---|---|---|
| 1 | Backup to `ALLYBACKUP`, if that drive is connected and the copy is not complete yet. Then NVMe **Sanitize Block Erase** and power-off (a true cold power cycle) | ~5 min (+1–3 h for a backup) |
| 2 | Write tests with read-back, a **full-disk** unique-pattern write and verify, more tests with HMB on, then the **VERDICT** | 2–6 h |

The verdict is shown on screen and saved in `ALLYLOGS\revive_N\00_SUMMARY.txt`. Next to it, `REPORT_public.md` is a short report with the serial numbers masked, ready to paste into a [result report](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml).

## How it works

```mermaid
flowchart TD
    A([Boot the USB stick]) --> B{MODE in ally-ssd.conf}
    B -- "diag (default)" --> C["Read-only diagnostics<br/>every NVMe set to read-only first<br/>SMART, error log, self-test, full surface read"]
    C --> D[/"diag_N/00_SUMMARY.txt"/] --> M{"menu on the screen<br/>(d-pad / volume, A)"}
    M -- "Power off, or 10 min idle" --> OFF([power off])
    M -- "ERASE + REVIVE<br/>(hold A 3 s)" --> G
    B -- "revive + TARGET_SN" --> G{"serial found exactly once<br/>and model matches?"}
    G -- no --> X["refuse: nothing written"] --> OFF
    G -- yes --> BK{"ALLYBACKUP drive<br/>connected?"}
    BK -- "yes" --> CP["copy the whole SSD to disk.vhd<br/>(resumes next boot if interrupted)"]
    CP -- "copy incomplete / no space" --> X
    CP -- complete --> S1
    BK -- no --> S1["Boot 1: Sanitize Block Erase<br/>(fallback: Format NVM, then retry)"]
    S1 --> OFF1([power off = cold power cycle])
    OFF1 --> S2["Boot 2: reload nvme driver with HMB OFF<br/>write ladder 4K → 1M → 16M → 128M → 1G<br/>each block read back and compared"]
    S2 --> F["whole-disk AES-CTR unique pattern<br/>write + compare (catches misdirected writes)"]
    F --> H["reload driver with HMB ON<br/>write ladder again"]
    H --> V[/"VERDICT in revive_N/00_SUMMARY.txt"/] --> OFF
```

**Why sanitize, and not a simple format?** On the real drive, *Format NVM* cleared the read-only flag. The very first 256 MB write then hung the controller (`CSTS=0x1`, reset failed, device disabled). *Sanitize Block Erase* rebuilds the drive's internal mapping. After it, the same drive took **1 TB of writes with zero errors**. The full story is in the [case study](docs/case-study.md).

**Why the extra steps?**

- APST, ASPM and runtime power management are disabled, so a flaky low-power transition can't be mistaken for a dead drive.
- The I/O timeout is raised to 255 s.
- Every write step runs under a watchdog, so a hung controller leads to a clear verdict instead of a frozen screen.
- The Samsung BM9H1 is a DRAM-less drive that keeps its mapping table in the console's RAM, the Host Memory Buffer (HMB). The tool therefore tests **with HMB off and with HMB on**, and tells you if HMB is the trigger.

## Verdicts and what to do next

| VERDICT | Meaning | Next step |
|---|---|---|
| **ALIVE** | Full-disk write and verify passed, with HMB off and on | [Reinstall Windows](#after-a-successful-revive) and keep using it. It locked itself once, so keep your saves in the cloud |
| **WORKS ONLY WITHOUT HMB** | Fine without HMB, fails with it | Replace the SSD. Stop-gap in Windows: `HKLM\SYSTEM\CurrentControlSet\Control\StorPort` → DWORD `HMBAllocationPolicy` = `0` |
| **UNRELIABLE** | Small writes OK, the full-disk verify failed | Replace the SSD |
| **DEAD** | The first write test failed or hung the controller | Replace the SSD |
| **STILL READ-ONLY** | Sanitize and format did not clear the read-only flag | Replace the SSD |
| **NOT DETECTED** | The drive disappeared from PCIe after the cold boot | Replace the SSD |

**Replacement for the Ally X:** an **M.2 2280** PCIe 4.0 NVMe, single-sided, without a heatsink. A TLC drive (for example a Samsung 990 EVO Plus or a WD SN7100) is a better pick than another QLC one.

## Safety

ally-ssd-revive is built so that the destructive path is hard to reach by accident:

- **Read-only by default.** With no config, a missing config, or an unknown mode, the stick runs diagnostics, and every NVMe block device is switched to read-only (`blockdev --setro`) first.
- **NVMe stays hidden while booting.** The NVMe driver is left out of the initramfs, so no NVMe partition is visible, let alone probed or mounted, while the system looks for the stick. The toolkit loads the driver itself.
- **Armed by serial number.** Revive starts only when `TARGET_SN` matches **exactly one** NVMe drive. The tool never assumes `/dev/nvme0`, and it looks the target up again by serial after each driver reload. Other drives in a desktop PC are never touched.
- **Model guard.** Revive also requires the model to contain `MODEL_MATCH`. The default is `MZVMA`, the Samsung BM9H1 family. Use `ANY` for other SSDs.
- **Hard to arm by accident.** The boot menu entries can force diagnostics or turn the toolkit off, but never start a revive. The menu after diagnostics offers the erase only for a drive those diagnostics just found read-only and whose model passes the model guard. It acts only after you **hold A for 3 seconds** on a screen that names the drive; a tap, B, or no input does nothing. The other way is a deliberate rename of `ally-ssd.conf.revive`, on another device.
- **Backup before erase.** If an `ALLYBACKUP` drive is connected, revive erases nothing until the whole SSD has been copied to it. If the drive is too small, read-only or FAT32, revive stops with nothing erased. The backup drive must be USB; NVMe drives are never written to.
- **Serials stay private.** `REPORT_public.md` masks every NVMe and machine serial (`S7********56`).
- **Refuses** if the target holds the boot stick or the log partition, or has anything mounted.
- **Config is parsed, never executed.** Notepad's CRLF line endings, a BOM, quotes and comments are all fine.
- **Ends cleanly.** Every path ends in a clean power-off, so the tool doesn't add another unsafe shutdown to a drive that may have died from them.
- **Tested on every commit.** CI boots the real image in QEMU with **Secure Boot on** (OVMF with Microsoft's keys; one scenario with it off) and **two** NVMe drives. A decoy drive is enumerated first, and the test fails if even one bit on it changes. The test also checks:
  - the empty-serial, wrong-serial and wrong-model refusals;
  - a real exFAT backup drive (the `disk.vhd` must match the target byte for byte and carry a valid VHD footer);
  - a too-small backup drive, which must stop the revive before the erase;
  - the generated `ally-ssd.conf.revive`, and that no serial leaks into `REPORT_public.md`;
  - the menu, with keys pressed into the VM: no erase item for an untested model, a tap and B on the confirmation do nothing, a 3-second hold starts stage 1;
  - stage 1 → stage 2 → done.

  The menu also has [unit tests](test/test_menu.py) with scripted gamepad events.

  See [`test/e2e.sh`](test/e2e.sh).

> [!WARNING]
> Revive **irreversibly erases** the target SSD. There is no warranty of any kind (see [LICENSE](LICENSE)). The method worked on one real drive; it may not work on yours.

## After a successful revive

1. **BIOS:** set the correct **date and time**. On the test Ally the clock had reset to months in the past, which can break HTTPS downloads during recovery.
2. **BIOS:** if you turned **Secure Boot** off, turn it back on. Anti-cheat games need it.
3. **Reinstall Windows:**
   - **ASUS Cloud Recovery** in the BIOS, if your model offers it. This brings the drivers, Armoury Crate and the full-screen experience.
   - Otherwise, use a Windows 11 USB from Microsoft plus the drivers from ASUS support for your model. The license is stored in the BIOS (OA3), so Windows activates by itself.
4. Check **Settings → System → Storage → Advanced storage settings → Disks & volumes → Properties → Drive health**. There should be no warnings.
5. Keep game saves in the cloud. Avoid letting the device die at 0% while asleep, and avoid forced power-offs. A sudden power loss is the most likely trigger.

## FAQ

<details>
<summary><b>How do I get my data off first?</b></summary>

Read-only mode still allows reads: on the test unit all 1 TB read back with 0 errors.

1. Take a USB drive bigger than the SSD (a 1 TB SSD needs at least 1 TB free). Format it as **exFAT** with the volume label **`ALLYBACKUP`**. On Windows: right-click the drive → Format → File system exFAT, Volume label `ALLYBACKUP`.
2. Connect it to the second USB-C port and boot the stick, in diagnostics or revive mode. The copy starts by itself and shows its progress and time left. If it is interrupted, it resumes at the next boot.
3. On a Windows PC, open `ALLYBACKUP\ally-ssd-backup\<model>_<serial>\disk.vhd` with a double-click. It shows up as an extra disk. With BitLocker or device encryption on, Windows asks for the **recovery key** (account.microsoft.com/devices/recoverykey). Copy your files, then eject the disk.

The Ally X has two USB-C ports: one for the stick and one for the backup drive. With a USB-C hub that passes power through, the charger fits as well. Otherwise start with a full battery; a 1 TB copy takes 1–3 h on USB 3.

A finished copy is reused, so a revive started later won't copy the SSD again. To make a fresh copy, delete that folder.
</details>

<details>
<summary><b>Why two boots?</b></summary>

After sanitize the controller should come back from a **real power-off**, not a warm reset. On the Ally this is the only true cold reset you can get without opening the case. The state between boots lives in `ALLYLOGS\revive_state`.
</details>

<details>
<summary><b>Do I need to turn Secure Boot off?</b></summary>

Normally not; the ROG Xbox Ally X boots it with Secure Boot on. The image is a small Debian 13 system with a signed boot chain: `shim` signed by Microsoft, then GRUB and the Linux kernel signed by Debian. Firmware that trusts Microsoft's third-party UEFI CA boots it with Secure Boot on, and the kernel then runs in lockdown mode, which the toolkit doesn't mind. Booting the stick this way also leaves BitLocker alone: Windows won't ask for the recovery key afterwards.

If your firmware still refuses the stick, look for an option such as *Allow Microsoft 3rd Party UEFI CA*, or turn Secure Boot off. If Windows on the drive uses BitLocker or device encryption, either suspend it first in an admin PowerShell (`Suspend-BitLocker -MountPoint "C:" -RebootCount 0`, later `Resume-BitLocker -MountPoint "C:"`), or turn Secure Boot back on before Windows starts again. Otherwise Windows asks for the [recovery key](https://account.microsoft.com/devices/recoverykey).
</details>

<details>
<summary><b>Will it work on another SSD or another PC?</b></summary>

Probably, if the drive is in the same state: `critical_warning` bit 3, healthy spare, and no media errors. Set `MODEL_MATCH` to part of your model, or to `ANY`. Any x86-64 UEFI machine works. In a desktop with several NVMe drives, only the one with your serial is touched. Please [report your result](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml), whether it worked or not. That is how the compatibility table grows.
</details>

<details>
<summary><b>Is there a firmware update that fixes this?</b></summary>

Not publicly, for the BM9H1 with firmware `MXE7001Q` (as of December 2026). There is no Samsung or ASUS updater for it. Do **not** flash retail Samsung firmware onto an OEM drive.
</details>

<details>
<summary><b>The screen does not change for a long time. Is it stuck?</b></summary>

Long steps (full read, backup, erase, full-disk write and verify) show a progress bar with the percentage and the time left, updated every 5 s. A 1 TB QLC drive writes at about 140 MB/s once its SLC cache is full, so the full write takes about 2 h. Every step has a watchdog: a truly hung drive ends in a verdict, not an endless wait.
</details>

<details>
<summary><b>The buttons do nothing in the menu</b></summary>

The menu reads every input device directly: the built-in gamepad (d-pad, A, B), the volume buttons, and any USB keyboard (arrows, Enter, Esc). If none of them respond, it powers off by itself after 10 minutes, and you can still arm the revive by renaming `ally-ssd.conf.revive` (see step 4).

To help fix it, boot the stick and pick **"button test"** in the boot menu, then press every button. It writes nothing to any SSD, ends 30 s after the last press, and saves `ALLYLOGS\inputtest_N.txt` with the codes of what you pressed. Attach that file to an [issue](https://github.com/smoke0leg/ally-ssd-revive/issues).
</details>

<details>
<summary><b>I don't want a custom image. Can I build the stick by hand?</b></summary>

Yes, with Secure Boot off. Write the [official SystemRescue 13.03 ISO](https://www.system-rescue.org/Download/) with Rufus (ISO mode). Then copy `usb/ally-ssd/` and `usb/autorun/` from this repo to the root of the stick. The scripts detect SystemRescue and run from its autorun.

Without the second partition, logs and `ally-ssd.conf` go to the stick's own partition. The extra kernel parameters are also applied at runtime. The on-screen menu and the large font work there too.
</details>

## Compatibility

| Device | SSD | Firmware | Result |
|---|---|---|---|
| ROG Xbox Ally X (RC73XA) | Samsung BM9H1 `MZVMA1T0HCLD-00BTW` 1 TB, QLC, DRAM-less | MXE7001Q | ✅ **ALIVE**. [Case study](docs/case-study.md) |
| ROG Ally X (RC72LA) | Samsung BM9H1 | – | should behave the same, not yet reported |
| Any x86-64 UEFI PC | any NVMe in read-only mode | – | `MODEL_MATCH=ANY`, [report it](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml) |

## Build it yourself

The release image is built by GitHub Actions:

- [`build/rootfs.sh`](build/rootfs.sh) builds a minimal **Debian 13** live system with `mmdebstrap` inside a `debian:trixie` container. The kernel and AMD GPU firmware come from `trixie-backports`, so new handhelds are supported.
- It takes the signed boot chain from Debian's own packages (`shim-signed`, `grub-efi-amd64-signed`) and checks every signature with `sbverify`.
- It checks that each command the toolkit uses is present, and that the NVMe driver is **not** in the initramfs.
- [`build/build-image.sh`](build/build-image.sh) assembles the two FAT32 partitions with `mtools`, without loop mounts.

Every package and version is listed in `live/packages.txt` on the stick.

```bash
sudo apt install docker.io mtools dosfstools fdisk xz-utils     # Debian/Ubuntu
build/build-image.sh v1.3.0          # -> dist/ally-ssd-revive-v1.3.0.img
test/e2e.sh dist/ally-ssd-revive-v1.3.0.img   # needs qemu-system-x86, qemu-utils, ovmf, jq, exfatprogs, sudo; KVM recommended
build/package.sh v1.3.0              # -> .img.xz + SHA256SUMS + release notes
```

```
build/rootfs.sh          Debian live root fs + signed boot chain (runs in a debian:trixie container)
build/rootfs-overlay/    systemd unit that starts the toolkit, initramfs hook without NVMe
usb/autorun/autorun      entry point started at boot (picks the mode)
usb/ally-ssd/menu.py     on-screen menu and button test (gamepad / volume buttons / keyboard via evdev)
usb/ally-ssd/common.sh   shared helpers: log partition, config parser, NVMe lookup, screen + progress,
                         ALLYBACKUP copy (ddrescue + VHD footer), public report masking
usb/ally-ssd/diag.sh     read-only diagnostics
usb/ally-ssd/revive.sh   sanitize + two-boot write/verify state machine
usb/ally-ssd/ally-ssd.conf   default config (MODE=diag)
build/                   image builder + packager
test/e2e.sh              QEMU end-to-end test with a decoy NVMe
```

## Contributing

Results from other devices are the most valuable contribution. Open a [result report](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml) and paste `REPORT_public.md` from `diag_N` or `revive_N`; its serial numbers are already masked. Code changes: see [CONTRIBUTING.md](CONTRIBUTING.md). Every PR is linted with ShellCheck and goes through the QEMU end-to-end test.

## Support the project

ally-ssd-revive is free and will stay free. If it brought your handheld back and saved you the price of a new SSD, you can say thanks through [PayPal](https://paypal.me/olegiudin). A result report from your device helps just as much.

## Credits and license

- Scripts: [MIT](LICENSE).
- The image contains [Debian](https://www.debian.org) 13 packages, free software under their own licenses (GPL and others). The exact list is in `live/packages.txt` on the stick. Sources are at [snapshot.debian.org](https://snapshot.debian.org) and [sources.debian.org](https://sources.debian.org). Each release describes its build in `BUILDINFO`.
- Versions up to 1.2 were based on [SystemRescue](https://www.system-rescue.org), which is also where the first real revive ran.
- Built on `nvme-cli`, `smartmontools`, `ddrescue` and `openssl`.
- Not affiliated with ASUS, Microsoft, Samsung or Debian. All trademarks belong to their owners.

<p align="center"><sub>If this saved your handheld, a ⭐ helps the next person find it.</sub></p>
