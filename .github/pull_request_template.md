## What and why

<!-- What does this change, and why? -->

## Safety checklist

- [ ] `diag.sh` still writes nothing to NVMe devices
- [ ] revive still targets the drive only by `TARGET_SN` (no device-name assumptions)
- [ ] every new path ends in a clean power-off
- [ ] `test/e2e.sh` covers the new behaviour (or explain why not)
