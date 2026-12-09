ALLYLOGS - log partition of the ally-ssd-revive USB stick
=========================================================

ally-ssd.conf          what the stick does at the next boot (MODE=diag / revive / off / inputtest).
ally-ssd.conf.revive   written by diag when it finds a read-only SSD: the same settings with
                       MODE=revive and the serial filled in. To arm the revive, delete ally-ssd.conf
                       and rename this file to ally-ssd.conf (a phone with USB-C can do it).
                       The menu on the screen after diagnostics does the same with a 3 s hold of A.
diag_N\                logs of read-only diagnostics run number N. Start with 00_SUMMARY.txt.
                       20_menu.txt shows every button press the menu at the end received.
revive_N\              logs of revive run number N. The VERDICT line is in 00_SUMMARY.txt.
REPORT_public.md       (inside diag_N\ and revive_N\) short report with serial numbers masked,
                       ready to paste into a GitHub result report.
inputtest_N.txt        button test log (boot menu entry "button test"): what each button sends.
revive_state           progress of the revive (2 = next boot runs stage 2, done = finished).
                       Delete it to start the revive from the beginning.

Backup: connect a USB drive labelled ALLYBACKUP (exFAT, bigger than the SSD) while the stick runs.
The read-only SSD is copied to ALLYBACKUP\ally-ssd-backup\<model>_<serial>\disk.vhd; open it on
Windows with a double-click (BitLocker asks for the recovery key if the disk was encrypted).

Guide: https://github.com/smoke0leg/ally-ssd-revive

00_SUMMARY.txt files contain the SSD serial number; REPORT_public.md files do not.
