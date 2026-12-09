#!/usr/bin/env python3
"""Unit tests for usb/ally-ssd/menu.py with scripted gamepad / keyboard events (no devices needed).

    python3 test/test_menu.py
"""
import argparse
import io
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'usb', 'ally-ssd'))
import menu  # noqa: E402

KEY, ABS = menu.EV_KEY, menu.EV_ABS
BTN_A, BTN_B, KEY_ENTER, KEY_VOLDOWN, KEY_ESC = 0x130, 0x131, 28, 114, 1


class FakeInputs:
    """Plays back [(seconds after start, [(type, code, value), ...]), ...]."""
    script = []

    def __init__(self, grab=True):
        self.t0 = time.monotonic()
        self.todo = list(FakeInputs.script)
        self.devs = {0: ('/dev/input/event0', 'Fake Gamepad')}

    def read(self, timeout):
        now = time.monotonic() - self.t0
        if self.todo and self.todo[0][0] <= now:
            _, evs = self.todo.pop(0)
            return [('Fake Gamepad', t, c, v) for t, c, v in evs]
        wait = timeout if not self.todo else min(timeout, self.todo[0][0] - now)
        time.sleep(max(0.0, wait))
        return []

    def close(self):
        pass


def press(code):
    return [(KEY, code, 1)]


def release(code):
    return [(KEY, code, 0)]


def run_menu(script, timeout=3.0, items=('11:Copy', '12:!ERASE', '0:Summary', '10:Power off'), summary='', log=''):
    FakeInputs.script = script
    args = argparse.Namespace(title='T', info=['~info', '+ok', '!bad'], item=list(items),
                              confirm=['!ALL DATA WILL BE ERASED'], summary=summary, timeout=timeout, log=log)
    out, sys.stdout = sys.stdout, io.StringIO()
    try:
        rc = menu.main_menu(args)
        screen = sys.stdout.getvalue()
    finally:
        sys.stdout = out
    menu._last_frame = None
    return rc, screen


menu.Inputs = FakeInputs
menu.HOLD_S = 0.6
fails = 0


def check(name, got, want):
    global fails
    ok = got == want
    fails += not ok
    print(('ok   ' if ok else 'FAIL ') + name + ('' if ok else ': got %r want %r' % (got, want)))


# event mapping
check('A = ok', menu.action(KEY, BTN_A, 1), ('ok', 1))
check('B = back', menu.action(KEY, BTN_B, 1), ('back', 1))
check('volume down = down', menu.action(KEY, KEY_VOLDOWN, 1), ('down', 1))
check('d-pad hat up', menu.action(ABS, menu.ABS_HAT0Y, -1), ('up', 1))
check('d-pad hat released', menu.action(ABS, menu.ABS_HAT0Y, 0), (None, None))
check('left stick ignored', menu.action(ABS, 0x01, -32000), (None, None))

# plain item: first item selected by A
check('A on first item', run_menu([(0.2, press(BTN_A))])[0], 11)
# d-pad down x3 (wraps past the end? no: 4 items -> Power off) then A
rc, _ = run_menu([(0.2, [(ABS, menu.ABS_HAT0Y, 1)]), (0.3, [(ABS, menu.ABS_HAT0Y, 0)]),
                  (0.4, press(KEY_VOLDOWN)), (0.5, press(KEY_VOLDOWN)), (0.6, press(KEY_ENTER))])
check('down x3 + Enter -> Power off', rc, 10)
check('up from the top wraps to the last item', run_menu([(0.2, [(ABS, menu.ABS_HAT0Y, -1)]), (0.3, press(BTN_A))])[0], 10)
# timeout
rc, screen = run_menu([], timeout=1.0)
check('timeout -> 13', rc, 13)
check('screen shows the menu marker', '[menu: main]' in screen, True)
check('screen shows info colours', menu.YEL + 'info' in screen and menu.RED + 'bad' in screen, True)

# dangerous item: tap does not confirm, hold does
rc, screen = run_menu([(0.2, press(KEY_VOLDOWN)), (0.3, press(BTN_A)), (0.4, release(BTN_A)),       # open confirm
                       (0.8, press(BTN_A)), (0.9, release(BTN_A)),                                    # short tap
                       (1.4, press(BTN_A))], timeout=5.0)                                            # hold
check('hold A on ERASE -> 12', rc, 12)
check('confirm screen shown', '[menu: confirm]' in screen and 'ALL DATA WILL BE ERASED' in screen, True)
rc, _ = run_menu([(0.2, press(KEY_VOLDOWN)), (0.3, press(BTN_A)), (0.4, release(BTN_A)),
                  (0.8, press(BTN_A)), (0.9, release(BTN_A))], timeout=2.5)
check('only taps on ERASE -> no erase, timeout', rc, 13)
rc, _ = run_menu([(0.2, press(KEY_VOLDOWN)), (0.3, press(BTN_A)), (0.4, release(BTN_A)),
                  (0.7, press(BTN_B)), (0.8, release(BTN_B))], timeout=2.0)
check('B on confirm -> back, timeout', rc, 13)
rc, _ = run_menu([(0.2, press(KEY_VOLDOWN)), (0.3, press(BTN_A)), (0.5, [(KEY, BTN_A, 2)] * 5)], timeout=2.0)
check('A held from the menu itself does not confirm', rc, 13)

# summary viewer
with tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False) as f:
    f.write('\n'.join('summary line %d' % i for i in range(100)))
rc, screen = run_menu([(0.2, press(KEY_VOLDOWN)), (0.3, press(KEY_VOLDOWN)), (0.4, press(BTN_A)),
                       (0.6, press(KEY_VOLDOWN)), (0.8, press(KEY_ESC)), (1.0, press(KEY_VOLDOWN)),
                       (1.1, press(BTN_A))], timeout=3.0, summary=f.name)
check('summary then back then Power off', rc, 10)
check('summary text shown', 'summary line 0' in screen and '[menu: summary]' in screen, True)
os.unlink(f.name)

# menu log (what the ROG Xbox Ally X gamepad sends: d-pad as a hat, View as BTN_Y/WEST)
with tempfile.TemporaryDirectory() as d:
    p = os.path.join(d, '20_menu.txt')
    rc, _ = run_menu([(0.2, [(ABS, menu.ABS_HAT0Y, 1)]), (0.3, [(ABS, menu.ABS_HAT0Y, 0)]),
                      (0.4, press(0x134)), (0.5, press(BTN_A)), (0.6, release(BTN_A)),
                      (0.9, press(BTN_A))], timeout=5.0, log=p)
    check('menu log run -> 12', rc, 12)
    log = open(p).read()
    for want in ('input devices: Fake Gamepad', 'ABS_HAT0Y 1 -> down', 'ABS_HAT0Y 0 -> -', 'BTN_Y/WEST 1 -> -',
                 'selected 12:!ERASE', 'confirmation: held', 'menu end: exit code 12'):
        check('menu log has ' + want, want in log, True)
    rc, _ = run_menu([], timeout=0.5, log=p)
    check('menu log records a timeout', 'menu end: exit code 13' in open(p).read(), True)

# button test log
with tempfile.TemporaryDirectory() as d:
    FakeInputs.script = [(0.1, press(BTN_A)), (0.2, release(BTN_A)), (0.3, [(ABS, menu.ABS_HAT0Y, 1)]),
                         (0.4, press(KEY_VOLDOWN)), (0.5, [(ABS, 0x00, 12345)])]
    out, sys.stdout = sys.stdout, io.StringIO()
    try:
        rc = menu.input_test(argparse.Namespace(log=os.path.join(d, 'inputtest_1.txt'), idle=1.0))
    finally:
        sys.stdout = out
    log = open(os.path.join(d, 'inputtest_1.txt')).read()
    check('button test rc', rc, 0)
    for want in ('BTN_A/SOUTH', 'ABS_HAT0Y', 'KEY_VOLUMEDOWN', 'ABS_X', '== summary'):
        check('button test log has ' + want, want in log, True)

print('menu tests: %s' % ('ALL OK' if not fails else '%d FAILED' % fails))
sys.exit(1 if fails else 0)
