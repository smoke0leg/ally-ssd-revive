# Case study: a ROG Xbox Ally X SSD that locked itself read-only

This is the real failure this toolkit was built for, step by step. Serial numbers and personal details are removed. Everything else is copied from the logs.

## The device

| | |
|---|---|
| Device | ASUS ROG Xbox Ally X (RC73XA), BIOS 317, Windows 11, BitLocker on |
| SSD | Samsung BM9H1 `MZVMA1T0HCLD-00BTW`, 1 TB, M.2 2280. It uses a Silicon Motion SM2269XT controller and QLC NAND, has no DRAM, and uses a 64 MiB Host Memory Buffer |
| Firmware | `MXE7001Q`. No public update exists from Samsung or ASUS |
| Usage | 389 power-on hours, **10,766 power cycles**, **28 unsafe shutdowns**, 3.94 TB written |

## Symptom

At power-on the handheld showed **"S.M.A.R.T Test Warning"** and the boot list was empty. ASUS's own UEFI SSD diagnostic still reported **PASS**, in one second.

## 1. Read-only diagnostics

This is what `diag.sh` checks today.

```text
critical_warning      : 0x08   (media placed in read-only mode; endurance group warning 0x08 too)
available_spare       : 100%
percentage_used       : 0%
media_errors          : 0
num_err_log_entries   : 0
full surface read     : 1024 GB, 0 errors, 1153 MB/s average
short self-test       : fails only in segment 2 ("SMART check") - a consequence of the flag
GPT / ESP             : intact (bootmgfw.efi + BCD present, Windows Boot Manager in NVRAM)
```

**Conclusion:** the firmware forced the drive read-only. The NAND was not worn out and the bootloader was not damaged. Every byte could still be read.

## 2. First attempt: Format NVM (what *not* to do)

| Step | Result |
|---|---|
| Write probe before format | refused: `sct 0x1 / sc 0x82 Attempted Write to Read Only Range` |
| `nvme format --ses=1` | OK in 2.5 min. `critical_warning` → **0** |
| First 256 MB direct write | I/O timeouts, then `controller reset failed (CSTS=0x1)`, `FLR not ready after 65 s`, device disabled. The block device became 0 bytes |

Format clears the **flag**, but not whatever broke inside the controller. The drive looks writable and then hangs on the first real write.

## 3. Research

- No firmware for `MXE7001Q` exists anywhere public.
- ASUS's Samsung SSD updater package for this platform only covers a different Samsung family.
- Silicon Motion mass-production tools for the SM2269XT don't support Samsung's NAND configuration.
- No documented revival of a `0x08` BM9H1 was found.

The remaining standard tool was **NVMe Sanitize**. It is in the drive's capabilities (`sanicap 0x60000002`, Block Erase supported). Unlike Format, it makes the controller rebuild its internal state.

## 4. The revive (this toolkit)

The handheld was powered off cold, then booted from the stick twice.

**Boot 1: Sanitize Block Erase with AUSE**

```text
08:48:41 critical_warning = 0; sanitize-log = 0 65535
08:48:41 sanitize started - polling
08:49:43   sanitize running 61s, progress 46%
08:50:44   sanitize running 123s, progress 93%
08:50:55 sanitize: started; completed OK in 134s (sstat=257)   <- 0x101: completed, global data erased
```

**Boot 2: write tests**

The nvme driver was reloaded with `max_host_mem_size_mb=0`, so HMB was off. The log reports `min host memory (64 MiB) above limit (0 MiB)`.

```text
ladder #1, HMB off : 4K, 1M, 16M, 128M, 1G, middle 128M, end 128M - all written, read back, identical
full-disk write    : 976,762 MiB of AES-128-CTR stream in 6961 s (~140 MiB/s)
                     ~450 MiB/s for the first ~260 GiB (SLC cache), then 100-140 MiB/s (QLC direct)
full-disk verify   : cmp of the whole disk against the regenerated stream: identical, 762 s (~1.3 GB/s)
ladder #2, HMB on  : PASS (1 GiB write 8 s, because the disk was now full of data)
temperature        : 74-77 °C composite, 78-80 °C sensor 1, no thermal throttling events
dmesg              : no timeouts, no resets, no I/O errors
final SMART        : critical_warning 0, spare 100%, used 1%, media_errors 0, unsafe_shutdowns 29

VERDICT: ALIVE: full 1 TB write+verify passed with HMB off, and writes with HMB on passed.
```

A unique AES-CTR pattern is used instead of zeros on purpose. If the controller wrote a block to the wrong place (a mapping-table bug), `cmp` would find it. A zero fill would not.

## Why did it happen?

This can't be proven from the outside. These are the likely factors, in order:

1. **Sudden power loss while the mapping table lived in host RAM.** A DRAM-less drive keeps part of its mapping in the console's memory (HMB). The drive logged 28 unsafe shutdowns, for example when the battery ran out during sleep or after a forced power-off.
2. **Constant power cycling.** There were 10,766 power cycles in 389 hours, about 28 per hour. That is typical of Modern Standby on a handheld, and it exercises the drive's power-loss paths all the time.
3. **A firmware bug** in a young OEM firmware with no public updates.

## Lessons

- `critical_warning` bit 3 on a drive with 100% spare and 0 media errors is **not wear**. It is worth one sanitize attempt before you buy a replacement.
- Clearing the flag with Format is not the same as fixing the drive. **Test with real writes**, and test the whole disk.
- Test with HMB off and with HMB on. If only HMB-on fails, the workaround and the risk are both different.
- Power the drive off cold between the erase and the tests.
- After recovery, check the BIOS clock. On this unit it had reset to months in the past.
