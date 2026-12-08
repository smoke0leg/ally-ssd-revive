# Changelog

## Unreleased

- Donations: Sponsor button (`.github/FUNDING.yml`) with a PayPal link, a badge and a "Support the project" section in both READMEs.

## v1.0.0 - 2026-12-08

First public release, based on the scripts that revived a real ROG Xbox Ally X SSD (see [case study](docs/case-study.md)).

- Bootable USB image based on SystemRescue 13.03 (pinned by SHA-256), with an `ALLYLOGS` partition for the config and the logs.
- `diag`: read-only NVMe diagnostics. Covers SMART, the error log, a self-test, the partition layout, the ESP and a full-surface read, and ends with a summary that tells you how to arm the revive.
- `revive`: a two-boot state machine. Boot 1 runs a sanitize block erase and a cold power cycle. Boot 2 runs a write ladder with HMB off, a full-disk AES-CTR write and verify, and a write ladder with HMB on, then gives the verdict.
- Safety: read-only by default, armed by serial number, model guard, the target is looked up by serial (never by device name), and the config file is parsed, never executed.
- Boot menu entries to force diagnostics or turn the toolkit off.
- CI: ShellCheck, an image build, and a QEMU end-to-end test with a decoy NVMe drive and seven scenarios.
