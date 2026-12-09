#!/usr/bin/env python3
"""ally-ssd-revive :: on-screen menu that needs no keyboard.

Input comes straight from every /dev/input/event* device (evdev), so the menu works with a
gamepad (d-pad + A/B), the volume buttons or a keyboard, with no driver setup. Devices plugged
in later are picked up too. Output is plain ANSI on stdout (the console). Standard library only.

  menu.py main --title T [--info LINE]... --item CODE:LABEL... [--confirm LINE]...
               [--summary FILE] [--timeout S] [--log FILE]
      -> exit code = CODE of the chosen item (an item whose label starts with "!" needs a
         3-second hold of A / Enter on a confirmation screen); 13 = timeout, 3 = error.
         CODE 0 = show the summary file (handled here).
      Line prefixes for --info / --confirm: "!" red, "~" yellow, "+" green.
  menu.py input-test --log FILE [--idle S]
      -> shows and logs every button press until nothing is pressed for S seconds.
"""
import argparse
import fcntl
import glob
import os
import select
import struct
import sys
import time

EV_SYN, EV_KEY, EV_ABS, EV_MSC = 0x00, 0x01, 0x03, 0x04
ABS_HAT0X, ABS_HAT0Y = 0x10, 0x11
EVENT = struct.Struct('llHHi')          # struct input_event on 64-bit Linux
EVIOCGRAB = 0x40044590
HOLD_S = 3.0
EXIT_TIMEOUT, EXIT_ERROR = 13, 3

UP, DOWN, OK, BACK = 'up', 'down', 'ok', 'back'
KEYMAP = {
    103: UP, 115: UP, 0x220: UP,                     # KEY_UP, KEY_VOLUMEUP, BTN_DPAD_UP
    108: DOWN, 114: DOWN, 0x221: DOWN,               # KEY_DOWN, KEY_VOLUMEDOWN, BTN_DPAD_DOWN
    28: OK, 96: OK, 57: OK, 0x130: OK, 0x13b: OK,    # KEY_ENTER, KEY_KPENTER, KEY_SPACE, BTN_A, BTN_START
    1: BACK, 14: BACK, 0x131: BACK,                  # KEY_ESC, KEY_BACKSPACE, BTN_B
}
NAMES = {
    1: 'KEY_ESC', 14: 'KEY_BACKSPACE', 28: 'KEY_ENTER', 57: 'KEY_SPACE', 96: 'KEY_KPENTER',
    103: 'KEY_UP', 105: 'KEY_LEFT', 106: 'KEY_RIGHT', 108: 'KEY_DOWN', 113: 'KEY_MUTE',
    114: 'KEY_VOLUMEDOWN', 115: 'KEY_VOLUMEUP', 116: 'KEY_POWER', 125: 'KEY_LEFTMETA',
    0x130: 'BTN_A/SOUTH', 0x131: 'BTN_B/EAST', 0x132: 'BTN_C', 0x133: 'BTN_X/NORTH', 0x134: 'BTN_Y/WEST',
    0x135: 'BTN_Z',
    0x136: 'BTN_TL', 0x137: 'BTN_TR', 0x138: 'BTN_TL2', 0x139: 'BTN_TR2', 0x13a: 'BTN_SELECT',
    0x13b: 'BTN_START', 0x13c: 'BTN_MODE', 0x13d: 'BTN_THUMBL', 0x13e: 'BTN_THUMBR',
    0x220: 'BTN_DPAD_UP', 0x221: 'BTN_DPAD_DOWN', 0x222: 'BTN_DPAD_LEFT', 0x223: 'BTN_DPAD_RIGHT',
    0x14a: 'BTN_TOUCH',
}
ABS_NAMES = {0: 'ABS_X', 1: 'ABS_Y', 2: 'ABS_Z', 3: 'ABS_RX', 4: 'ABS_RY', 5: 'ABS_RZ',
             0x10: 'ABS_HAT0X', 0x11: 'ABS_HAT0Y', 0x35: 'ABS_MT_POSITION_X', 0x36: 'ABS_MT_POSITION_Y'}
NO_GRAB = ('power button', 'sleep button', 'lid switch', 'video bus')

RED, YEL, GRN, BOLD, REV, OFF = '\x1b[1;31m', '\x1b[1;33m', '\x1b[1;32m', '\x1b[1m', '\x1b[7m', '\x1b[0m'


def action(etype, code, value):
    """evdev event -> (UP|DOWN|OK|BACK, value) or (None, None). value: 1 press, 0 release, 2 repeat."""
    if etype == EV_KEY and code in KEYMAP:
        return KEYMAP[code], value
    if etype == EV_ABS and code == ABS_HAT0Y and value != 0:
        return (UP if value < 0 else DOWN), 1
    return None, None


def evname(etype, code):
    return NAMES.get(code, 'KEY_%#x' % code) if etype == EV_KEY else ABS_NAMES.get(code, 'ABS_%#x' % code)


def devname(path):
    try:
        with open('/sys/class/input/%s/device/name' % os.path.basename(path)) as f:
            return f.read().strip()
    except OSError:
        return '?'


class Inputs:
    """All evdev devices, re-scanned every 2 s; grabbed so key presses don't echo on the console."""

    def __init__(self, grab=True):
        self.devs = {}
        self.grab = grab
        self.last_scan = 0.0
        self.scan()

    def scan(self):
        known = {p for p, _ in self.devs.values()}
        for p in sorted(glob.glob('/dev/input/event*')):
            if p in known:
                continue
            try:
                fd = os.open(p, os.O_RDONLY | os.O_NONBLOCK)
            except OSError:
                continue
            name = devname(p)
            if self.grab and not any(x in name.lower() for x in NO_GRAB):
                try:
                    fcntl.ioctl(fd, EVIOCGRAB, 1)
                except OSError:
                    pass
            self.devs[fd] = (p, name)
        self.last_scan = time.monotonic()

    def read(self, timeout):
        """-> list of (device name, type, code, value)"""
        if time.monotonic() - self.last_scan > 2:
            self.scan()
        if not self.devs:
            time.sleep(timeout)
            return []
        ready, _, _ = select.select(list(self.devs), [], [], timeout)
        out = []
        for fd in ready:
            try:
                data = os.read(fd, EVENT.size * 64)
            except BlockingIOError:
                continue
            except OSError:                       # device unplugged
                os.close(fd)
                del self.devs[fd]
                continue
            for i in range(0, len(data) - EVENT.size + 1, EVENT.size):
                _, _, t, c, v = EVENT.unpack_from(data, i)
                out.append((self.devs[fd][1], t, c, v))
        return out

    def close(self):
        for fd in list(self.devs):
            os.close(fd)
        self.devs = {}


def size():
    try:
        s = os.get_terminal_size(sys.stdout.fileno())
        if s.columns >= 40 and s.lines >= 12:
            return s.columns, s.lines
    except OSError:
        pass
    return 80, 25


def paint(line, width):
    """'!text' red, '~text' yellow, '+text' green; cut to the screen width."""
    color = {'!': RED, '~': YEL, '+': GRN}.get(line[:1], '')
    text = line[1:] if color else line
    text = text[:width - 1]
    return color + text + OFF if color else text


_last_frame = None


def draw(lines):
    global _last_frame
    if lines == _last_frame:            # nothing changed: don't repaint (keeps a serial console quiet)
        return
    _last_frame = list(lines)
    w, h = size()
    out = ['\x1b[H']
    for ln in lines[:h - 1]:
        out.append(ln + '\x1b[K\n')
    out.append('\x1b[J')
    sys.stdout.write(''.join(out))
    sys.stdout.flush()


def bar(frac, width=30):
    n = int(max(0.0, min(1.0, frac)) * width)
    return '[' + '#' * n + '.' * (width - n) + ']'


def mmss(s):
    s = max(0, int(s))
    return '%d:%02d' % (s // 60, s % 60)


def show_summary(inp, path, timeout):
    try:
        with open(path, errors='replace') as f:
            text = [ln.rstrip('\n').replace('\t', '    ') for ln in f]
    except OSError:
        text = ['(summary not found: %s)' % path]
    top, last = 0, time.monotonic()
    while True:
        w, h = size()
        page = h - 4
        view = [BOLD + 'FULL SUMMARY  (%d-%d of %d lines)' % (top + 1, min(top + page, len(text)), len(text)) + OFF, '']
        view += [ln[:w - 1] for ln in text[top:top + page]]
        view += [''] * (page - len(text[top:top + page]))
        view.append('Up/Down: scroll   A or B: back   [menu: summary]')
        draw(view)
        for _, t, c, v in inp.read(0.5):
            a, val = action(t, c, v)
            if a is None or val == 0:
                continue
            last = time.monotonic()
            if a == UP:
                top = max(0, top - page // 2)
            elif a == DOWN:
                top = min(max(0, len(text) - page), top + page // 2)
            else:
                return
        if time.monotonic() - last > timeout:
            return


def confirm(inp, title, lines, timeout):
    """Hold A / Enter for HOLD_S seconds -> True. B, or no input for `timeout` s -> False."""
    held_since, last = None, time.monotonic()
    while True:
        now = time.monotonic()
        frac = (now - held_since) / HOLD_S if held_since else 0.0
        if frac >= 1.0:
            return True
        view = [RED + title + OFF, '']
        view += [paint(ln, size()[0]) for ln in lines]
        view += ['', BOLD + 'HOLD A (or Enter) for 3 seconds to erase.' + OFF + '   B: back, nothing is erased', '',
                 '  ' + bar(frac) + ('  keep holding...' if held_since else ''), '',
                 '[menu: confirm] back to the menu in %s' % mmss(timeout - (now - last))]
        draw(view)
        for _, t, c, v in inp.read(0.1):
            a, val = action(t, c, v)
            if a is None:
                continue
            last = time.monotonic()
            if a == OK:
                if val == 1:
                    held_since = time.monotonic()
                elif val == 0:
                    held_since = None
            elif a == BACK and val == 1:
                return False
        if held_since is None and time.monotonic() - last > timeout:
            return False


def main_menu(args):
    items = []
    for it in args.item:
        code, _, label = it.partition(':')
        items.append((int(code), label))
    if not items:
        return EXIT_ERROR
    inp = Inputs()
    sel, last = 0, time.monotonic()
    log, t0 = None, time.monotonic()
    if getattr(args, 'log', ''):
        try:
            log = open(args.log, 'a', buffering=1)
        except OSError:
            log = None

    def note(msg):                      # what the menu saw: answers "the buttons did nothing" reports
        if log:
            log.write('%8.1f  %s\n' % (time.monotonic() - t0, msg))

    note('menu start; input devices: ' + ', '.join(sorted({n for _, n in inp.devs.values()})))
    sys.stdout.write('\x1b[?25l\x1b[2J')
    rc = EXIT_ERROR
    try:
        while True:
            w, _ = size()
            left = args.timeout - (time.monotonic() - last)
            if left <= 0:
                rc = EXIT_TIMEOUT
                return rc
            view = [BOLD + args.title[:w - 1] + OFF, '']
            view += [paint(ln, w) for ln in args.info]
            view.append('')
            for i, (code, label) in enumerate(items):
                danger = label.startswith('!')
                text = ('  > ' if i == sel else '    ') + (label[1:] if danger else label)
                text = text[:w - 1]
                if i == sel:
                    text = REV + (RED if danger else '') + text + OFF
                elif danger:
                    text = RED + text + OFF
                view.append(text)
            view += ['', 'D-pad or volume buttons: move    A or Enter: select',
                     '[menu: main] powers off by itself in %s if nothing is pressed' % mmss(left)]
            draw(view)
            for name, t, c, v in inp.read(0.5):
                a, val = action(t, c, v)
                if t == EV_KEY or (t == EV_ABS and c in (ABS_HAT0X, ABS_HAT0Y)):
                    note('%s / %s %d -> %s' % (name, evname(t, c), v, a if a and val else '-'))
                if a is None or val == 0:
                    continue
                last = time.monotonic()
                if a == UP:
                    sel = (sel - 1) % len(items)
                elif a == DOWN:
                    sel = (sel + 1) % len(items)
                elif a == OK and val == 1:
                    code, label = items[sel]
                    note('selected %d:%s' % (code, label))
                    if code == 0:
                        show_summary(inp, args.summary, min(args.timeout, 300))
                    elif label.startswith('!'):
                        held = confirm(inp, label[1:], args.confirm, min(args.timeout, 60))
                        note('confirmation: ' + ('held for %g s' % HOLD_S if held else 'back / timeout'))
                        if held:
                            rc = code
                            return rc
                    else:
                        rc = code
                        return rc
                    last = time.monotonic()
    finally:
        note('menu end: exit code %d' % rc)
        if log:
            log.close()
        inp.close()
        sys.stdout.write(OFF + '\x1b[?25h\x1b[2J\x1b[H')
        sys.stdout.flush()


def input_test(args):
    inp = Inputs()
    log = open(args.log, 'a', buffering=1)
    try:
        with open('/proc/bus/input/devices') as f:
            log.write('== /proc/bus/input/devices\n' + f.read() + '\n== events (time device type code value)\n')
    except OSError as e:
        log.write('cannot read /proc/bus/input/devices: %s\n' % e)
    seen, recent = {}, []
    t0 = last = time.monotonic()
    sys.stdout.write('\x1b[?25l\x1b[2J')
    try:
        while time.monotonic() - last < args.idle:
            for name, t, c, v in inp.read(0.2):
                if t in (EV_SYN, EV_MSC):
                    continue
                what = evname(t, c)
                log.write('%8.2f  %s  type=%d code=%#x value=%d %s\n' % (time.monotonic() - t0, name, t, c, v, what))
                seen[(name, what)] = seen.get((name, what), 0) + 1
                if t == EV_ABS and c not in (ABS_HAT0X, ABS_HAT0Y):
                    continue                    # sticks / touch: logged, but they don't keep the test alive
                last = time.monotonic()
                a, _ = action(t, c, v)
                recent.append('%-26s %-16s %3d  %s' % (name[:26], what, v, '-> ' + a if a and v else ''))
                recent = recent[-12:]
            view = [BOLD + 'BUTTON TEST - nothing is written to any SSD' + OFF, '',
                    'Press every button once: d-pad, A, B, X, Y, View, Menu, bumpers, volume +/-.',
                    'It ends %d s after the last press.  Log: %s' % (args.idle, os.path.basename(args.log)), '',
                    'Input devices: ' + ', '.join(sorted({n for _, n in inp.devs.values()}))[:size()[0] - 16], '',
                    'Last presses (device, button, value, menu action):']
            view += ['  ' + r for r in recent] + ['', '[menu: inputtest] ends in %s' % mmss(args.idle - (time.monotonic() - last))]
            draw(view)
    finally:
        log.write('== summary (device / button: events)\n')
        for (name, what), n in sorted(seen.items()):
            log.write('%s / %s: %d\n' % (name, what, n))
        log.close()
        inp.close()
        sys.stdout.write(OFF + '\x1b[?25h\x1b[2J\x1b[H')
        sys.stdout.flush()
    return 0


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest='cmd', required=True)
    m = sub.add_parser('main')
    m.add_argument('--title', default='ALLY SSD REVIVE')
    m.add_argument('--info', action='append', default=[])
    m.add_argument('--item', action='append', default=[])
    m.add_argument('--confirm', action='append', default=[])
    m.add_argument('--summary', default='')
    m.add_argument('--timeout', type=float, default=600)
    m.add_argument('--log', default='', help='append what the menu saw (devices, presses, result)')
    t = sub.add_parser('input-test')
    t.add_argument('--log', required=True)
    t.add_argument('--idle', type=float, default=30)
    a = p.parse_args()
    try:
        return main_menu(a) if a.cmd == 'main' else input_test(a)
    except KeyboardInterrupt:
        return EXIT_ERROR


if __name__ == '__main__':
    sys.exit(main())
