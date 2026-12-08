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

You only need the stick and a charger: no PC with a free M.2 slot, no screwdriver, no keyboard.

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

**You need:** a USB stick of 4 GB or more (it will be erased), a charger, and on the Ally a USB-C stick or a USB-C adapter.

### 1. Write the image

Download `ally-ssd-revive-*.img.xz` from the [latest release](https://github.com/smoke0leg/ally-ssd-revive/releases/latest). Write it with [Rufus](https://rufus.ie) or [balenaEtcher](https://etcher.balena.io), or with `dd`/`xz -dc` on Linux and macOS. You do not need to unpack it first.

### 2. Boot it: read-only diagnostics (safe)

1. Open the BIOS. On the ROG Ally family: hold **Volume −**, press **Power**, and keep holding **Volume −** until the BIOS appears. Turn **Secure Boot off**; it is in Advanced Mode, on the Security tab.
2. Boot the stick: in the BIOS, open **Boot Menu** and pick the USB stick.
3. Wait. The default boot entry starts by itself after 5 s. It writes **nothing** to any NVMe drive and powers off by itself after 15–50 min.

### 3. Read the result on any PC

Plug the stick into a PC and open the **`ALLYLOGS`** drive, then `diag_1\00_SUMMARY.txt`:

```text
nvme0    SAMSUNG MZVMA1T0HCLD-00BTW         sn=S7ZZNE0X123456         fw=MXE7001Q   critical_warning=8 (READ-ONLY)

* SAMSUNG MZVMA1T0HCLD-00BTW (sn S7ZZNE0X123456) is in READ-ONLY mode. Its data is still readable: BACK IT UP FIRST if you need it.
  To try the revive (ERASES ALL DATA on this SSD), edit ally-ssd.conf on the ALLYLOGS partition:
      MODE=revive
      TARGET_SN=S7ZZNE0X123456
```

> [!IMPORTANT]
> A read-only drive **can still be read**. If you need anything from it, copy it **now**. The revive erases everything. See [How do I get my data off first?](#faq)

### 4. Arm and run the revive (destroys all data on that SSD)

Edit `ALLYLOGS\ally-ssd.conf` in Notepad:

```ini
MODE=revive
TARGET_SN=S7ZZNE0X123456   # the serial from YOUR diag summary
```

Boot the stick **twice**, with the charger connected:

| Boot | What happens | Time |
|---|---|---|
| 1 | NVMe **Sanitize Block Erase**, then power-off (a true cold power cycle) | ~5 min |
| 2 | Write tests with read-back, a **full-disk** unique-pattern write and verify, more tests with HMB on, then the **VERDICT** | 2–6 h |

The verdict is in `ALLYLOGS\revive_2\00_SUMMARY.txt`.

## How it works

```mermaid
flowchart TD
    A([Boot the USB stick]) --> B{MODE in ally-ssd.conf}
    B -- "diag (default)" --> C["Read-only diagnostics<br/>every NVMe set to read-only first<br/>SMART, error log, self-test, full surface read"]
    C --> D[/"diag_N/00_SUMMARY.txt"/] --> OFF([power off])
    B -- "revive + TARGET_SN" --> G{"serial found exactly once<br/>and model matches?"}
    G -- no --> X["refuse: nothing written"] --> OFF
    G -- yes --> S1["Boot 1: Sanitize Block Erase<br/>(fallback: Format NVM, then retry)"]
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
- **Armed by serial number.** Revive starts only when `TARGET_SN` matches **exactly one** NVMe drive. The tool never assumes `/dev/nvme0`, and it looks the target up again by serial after each driver reload. Other drives in a desktop PC are never touched.
- **Model guard.** Revive also requires the model to contain `MODEL_MATCH`. The default is `MZVMA`, the Samsung BM9H1 family. Use `ANY` for other SSDs.
- **Boot menu can't arm it.** The menu entries can force diagnostics or turn the toolkit off, but never start a revive.
- **Refuses** if the target holds the boot stick or the log partition, or has anything mounted.
- **Config is parsed, never executed.** Notepad's CRLF line endings, a BOM, quotes and comments are all fine.
- **Ends cleanly.** Every path ends in a clean power-off, so the tool doesn't add another unsafe shutdown to a drive that may have died from them.
- **Tested on every commit.** CI boots the real image in QEMU with **two** NVMe drives. A decoy drive is enumerated first, and the test fails if even one bit on it changes. The test also checks the empty-serial, wrong-serial and wrong-model refusals, plus stage 1 → stage 2 → done. See [`test/e2e.sh`](test/e2e.sh).

> [!WARNING]
> Revive **irreversibly erases** the target SSD. There is no warranty of any kind (see [LICENSE](LICENSE)). The method worked on one real drive; it may not work on yours.

## After a successful revive

1. **BIOS:** set the correct **date and time**. On the test Ally the clock had reset to months in the past, which can break HTTPS downloads during recovery.
2. **BIOS:** turn **Secure Boot** back on. Anti-cheat games need it.
3. **Reinstall Windows:**
   - **ASUS Cloud Recovery** in the BIOS, if your model offers it. This brings the drivers, Armoury Crate and the full-screen experience.
   - Otherwise, use a Windows 11 USB from Microsoft plus the drivers from ASUS support for your model. The license is stored in the BIOS (OA3), so Windows activates by itself.
4. Check **Settings → System → Storage → Advanced storage settings → Disks & volumes → Properties → Drive health**. There should be no warnings.
5. Keep game saves in the cloud. Avoid letting the device die at 0% while asleep, and avoid forced power-offs. A sudden power loss is the most likely trigger.

## FAQ

<details>
<summary><b>How do I get my data off first?</b></summary>

Read-only mode still allows reads. The diagnostics read the whole surface, and on the test unit all 1 TB read back with 0 errors.

To copy data, choose **"toolkit off (plain SystemRescue shell)"** in the boot menu. This needs a keyboard via a USB-C hub. Then image the drive to an external disk:

```
ddrescue -n /dev/nvme0n1 /mnt/external/ssd.img ssd.map
```

Or mount NTFS partitions read-only with `ntfs-3g -o ro`. If BitLocker or device encryption was on, the partitions are encrypted. You will need the **recovery key** (account.microsoft.com/devices/recoverykey) to open the copy later.
</details>

<details>
<summary><b>Why two boots?</b></summary>

After sanitize the controller should come back from a **real power-off**, not a warm reset. On the Ally this is the only true cold reset you can get without opening the case. The state between boots lives in `ALLYLOGS\revive_state`.
</details>

<details>
<summary><b>Why must Secure Boot be off?</b></summary>

The image boots SystemRescue's own GRUB, which is not Microsoft-signed. Turn Secure Boot back on when you are done.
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

During the full-disk write the progress line updates every 10 minutes. A 1 TB QLC drive writes at about 140 MB/s once its SLC cache is full, so this stage takes about 2 h. Every step has a watchdog: a truly hung drive ends in a verdict, not an endless wait.
</details>

<details>
<summary><b>I don't want a 1.4 GB custom image. Can I build the stick by hand?</b></summary>

Yes. Write the [official SystemRescue 13.03 ISO](https://www.system-rescue.org/Download/) with Rufus (ISO mode). Then copy `usb/ally-ssd/` and `usb/autorun/` from this repo to the root of the stick.

Without the second partition, logs and `ally-ssd.conf` go to the stick's own partition. The extra kernel parameters are also applied at runtime.
</details>

## Compatibility

| Device | SSD | Firmware | Result |
|---|---|---|---|
| ROG Xbox Ally X (RC73XA) | Samsung BM9H1 `MZVMA1T0HCLD-00BTW` 1 TB, QLC, DRAM-less | MXE7001Q | ✅ **ALIVE**. [Case study](docs/case-study.md) |
| ROG Ally X (RC72LA) | Samsung BM9H1 | – | should behave the same, not yet reported |
| Any x86-64 UEFI PC | any NVMe in read-only mode | – | `MODEL_MATCH=ANY`, [report it](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml) |

## Build it yourself

The release image is built by GitHub Actions from the **official SystemRescue 13.03 ISO**, pinned by SHA-256. The build runs no root commands and loop-mounts nothing.

```bash
sudo apt install xorriso mtools dosfstools fdisk xz-utils      # Debian/Ubuntu
build/build-image.sh v1.0.0          # -> dist/ally-ssd-revive-v1.0.0.img
test/e2e.sh dist/ally-ssd-revive-v1.0.0.img   # needs qemu-system-x86, ovmf, jq; KVM recommended
build/package.sh v1.0.0              # -> .img.xz + SHA256SUMS + release notes
```

```
usb/autorun/autorun      entry point started by SystemRescue at boot (picks the mode)
usb/ally-ssd/common.sh   shared helpers: log partition, config parser, NVMe lookup
usb/ally-ssd/diag.sh     read-only diagnostics
usb/ally-ssd/revive.sh   sanitize + two-boot write/verify state machine
usb/ally-ssd/ally-ssd.conf   default config (MODE=diag)
build/                   image builder + packager
test/e2e.sh              QEMU end-to-end test with a decoy NVMe
```

## Contributing

Results from other devices are the most valuable contribution. Open a [result report](https://github.com/smoke0leg/ally-ssd-revive/issues/new?template=result.yml) and attach `00_SUMMARY.txt`, with the serial removed if you prefer. Code changes: see [CONTRIBUTING.md](CONTRIBUTING.md). Every PR is linted with ShellCheck and goes through the QEMU end-to-end test.

## Support the project

ally-ssd-revive is free and will stay free. If it brought your handheld back and saved you the price of a new SSD, you can say thanks through [PayPal](https://paypal.me/olegiudin). A result report from your device helps just as much.

## Credits and license

- Scripts: [MIT](LICENSE).
- The image contains [SystemRescue](https://www.system-rescue.org), free software under the GPL. Its sources are at [gitlab.com/systemrescue](https://gitlab.com/systemrescue/systemrescue-sources). Each release lists exactly what was changed (`BUILDINFO`).
- Built on `nvme-cli`, `smartmontools`, `ddrescue` and `openssl`.
- Not affiliated with ASUS, Microsoft, Samsung or SystemRescue. All trademarks belong to their owners.

<p align="center"><sub>If this saved your handheld, a ⭐ helps the next person find it.</sub></p>
