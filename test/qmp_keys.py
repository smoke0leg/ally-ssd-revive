#!/usr/bin/env python3
"""Drive the on-screen menu of a running QEMU guest: wait for text on its serial console and
press keys through QMP (they reach the guest as a PS/2 keyboard, read by menu.py via evdev).

    qmp_keys.py <qmp socket> <serial log> STEP...
STEPS:  wait=TEXT    wait until TEXT appears in the serial log after the current mark
        mark         move the mark to the current end of the serial log
        tap=KEY      press and release a QEMU qcode key (down, up, ret, esc, ...)
        hold=KEY:S   hold a key for S seconds
        sleep=S
"""
import json
import socket
import sys
import time

WAIT_S = 1500


def main(sock_path, serial_path, steps):
    for _ in range(300):
        try:
            conn = socket.socket(socket.AF_UNIX)
            conn.connect(sock_path)
            break
        except OSError:
            time.sleep(0.2)
    else:
        sys.exit('qmp_keys: cannot connect to %s' % sock_path)
    f = conn.makefile('rw')
    f.readline()                                    # greeting

    def cmd(name, **arguments):
        msg = {'execute': name}
        if arguments:
            msg['arguments'] = arguments
        f.write(json.dumps(msg) + '\n')
        f.flush()
        while True:
            reply = json.loads(f.readline())
            if 'event' not in reply:
                break
        if 'error' in reply:
            sys.exit('qmp_keys: %s -> %s' % (name, reply['error']))

    def key(k, down):
        cmd('input-send-event', events=[{'type': 'key', 'data': {'down': down, 'key': {'type': 'qcode', 'data': k}}}])

    def log_size():
        try:
            with open(serial_path, 'rb') as s:
                return len(s.read())
        except OSError:
            return 0

    cmd('qmp_capabilities')
    mark = 0
    for step in steps:
        kind, _, arg = step.partition('=')
        print('qmp_keys: %s' % step, flush=True)
        if kind == 'wait':
            t0 = time.time()
            while True:
                with open(serial_path, 'rb') as s:
                    data = s.read()
                i = data.find(arg.encode(), mark)
                if i >= 0:
                    mark = i + len(arg)
                    break
                if time.time() - t0 > WAIT_S:
                    sys.exit('qmp_keys: timeout waiting for %r' % arg)
                time.sleep(0.5)
        elif kind == 'mark':
            mark = log_size()
        elif kind == 'tap':
            key(arg, True)
            time.sleep(0.15)
            key(arg, False)
            time.sleep(0.6)
        elif kind == 'hold':
            k, secs = arg.split(':')
            key(k, True)
            time.sleep(float(secs))
            key(k, False)
        elif kind == 'sleep':
            time.sleep(float(arg))
        else:
            sys.exit('qmp_keys: unknown step %r' % step)
    print('qmp_keys: done', flush=True)


if __name__ == '__main__':
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3:])
