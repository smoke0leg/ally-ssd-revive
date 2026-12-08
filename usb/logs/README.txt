ALLYLOGS - log partition of the ally-ssd-revive USB stick
=========================================================

ally-ssd.conf   what the stick does at the next boot (MODE=diag / revive / off).
diag_N\         logs of read-only diagnostics run number N. Start with 00_SUMMARY.txt.
revive_N\       logs of revive run number N. The VERDICT line is in 00_SUMMARY.txt.
revive_state    progress of the revive (2 = next boot runs stage 2, done = finished).
                Delete it to start the revive from the beginning.

Guide: https://github.com/smoke0leg/ally-ssd-revive

Before sharing logs publicly, remove the SSD serial number (sn=...) if you want to keep it private.
