#!/usr/bin/env python3
"""hwtest.py - run the hardware tests (hwtest/) on a simulated Kobalt182.

Boots CP/M 2.2 from mpm-test.img, runs CFTEST and PORTTEST, then MP/M II
(MPMLDR), where CFTEST must refuse to run and PORTTEST runs while the
system ticks interrupt it.  Short runs: CFTEST with a few passes,
PORTTEST one second per register.

  hwtest.py mpm-test.img cpm22.bin [--cf-irq-fault] [--passes N] [--verbose]

Without --cf-irq-fault every test must report no errors.  With it (an IN
from the CF card reads 00H when an interrupt is acknowledged right after
it), CFTEST modes 1 and 3 and PORTTEST's CF status count under MP/M must
find errors, and CFTEST mode 2 (interrupts off) must stay clean.
"""

import argparse
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kobalt import Board                          # noqa: E402
from mpmtest import Session, make_cf              # noqa: E402
from z180 import Trap                             # noqa: E402

LIMIT = 400_000_000


def grab(b, start):
    return b.ser['A'].out[start:].decode('latin1')


def cftest_modes(text):
    """{mode: (bad sectors, bad bytes, read errors, interrupts)}"""
    res = {}
    for m in re.finditer(r'Mode (\d):.*?PRT0 interrupts (\d+)\s+bad sectors (\d+), '
                         r'bad bytes (\d+), read errors (\d+)', text, re.S):
        res[int(m.group(1))] = tuple(int(m.group(i)) for i in (3, 4, 5, 2))
    return res


def porttest(text):
    """{register: differing reads}"""
    res = {}
    for m in re.finditer(r'^(CF status|ESCC B RR12|Z180 CBAR|RAM byte).*?'
                         r'reads (\d+), different (\d+)', text, re.M):
        res[m.group(1)] = (int(m.group(2)), int(m.group(3)))
    return res


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('image')
    ap.add_argument('cpm')
    ap.add_argument('--cf-irq-fault', action='store_true')
    ap.add_argument('--passes', type=int, default=24)
    ap.add_argument('--verbose', action='store_true')
    a = ap.parse_args(argv)

    cf = make_cf(Path(a.image).read_bytes())
    b = Board(cf, echo=a.verbose)
    b.cf_irq_fault = a.cf_irq_fault
    cpm = Path(a.cpm).read_bytes()
    b.ram[0xDC00:0xDC00 + len(cpm)] = cpm
    b.cpu.pc = 0xF200
    b.cpu.sp = 0xFFDF
    t = Session(b, a.verbose)
    t0 = time.time()
    tag = 'with the CF/interrupt fault' if a.cf_irq_fault else 'no fault'
    print('== hwtest (%s)' % tag)
    try:
        t.cmd('A', 'A>', 'CFTEST %d' % a.passes)
        s = len(b.ser['A'].out)
        t.wait('A', 'Done.', LIMIT)
        cft = grab(b, s)
        t.cmd('A', 'A>', 'PORTTEST 1')
        s = len(b.ser['A'].out)
        t.wait('A', 'Done.', LIMIT)
        pt_cpm = grab(b, s)
        writes = b.cf.writes
        t.cmd('A', 'A>', 'MPMLDR')
        t.wait('A', 'MP/M II V2')
        t.cmd('A', '0A>', 'CFTEST')
        t.wait('A', 'not MP/M')
        t.cmd('A', '0A>', 'PORTTEST 1')
        s = len(b.ser['A'].out)
        t.wait('A', 'Done.', LIMIT)
        pt_mpm = grab(b, s)
        t.wait('A', '0A>')
    except (AssertionError, Trap) as e:
        print('\nFAIL: %s' % e)
        return 1

    print(cft.strip())
    print('-- PORTTEST under CP/M:\n' + pt_cpm.strip())
    print('-- PORTTEST under MP/M:\n' + pt_mpm.strip())
    modes = cftest_modes(cft)
    pc, pm = porttest(pt_cpm), porttest(pt_mpm)
    fails = []
    if sorted(modes) != [1, 2, 3] or len(pc) != 4 or len(pm) != 4:
        fails.append('could not parse the test output')
    else:
        bad = {m: v[0] + v[2] for m, v in modes.items()}
        if modes[1][3] == 0 or modes[3][3] == 0:
            fails.append('CFTEST saw no PRT0 interrupts in mode 1 or 3')
        if modes[2][3] != 0:
            fails.append('CFTEST mode 2 counted interrupts')
        if any(v[1] for v in pc.values()):
            fails.append('PORTTEST under CP/M found differences')
        if a.cf_irq_fault:
            if not (bad[1] and bad[3]):
                fails.append('CFTEST missed the injected fault (mode 1 or 3)')
            if bad[2]:
                fails.append('CFTEST mode 2 (interrupts off) found errors')
            if not pm['CF status'][1]:
                fails.append('PORTTEST under MP/M missed the injected fault')
            if any(pm[k][1] for k in pm if k != 'CF status'):
                fails.append('PORTTEST found differences outside the CF')
        else:
            if any(bad.values()):
                fails.append('CFTEST found errors without a fault')
            if any(v[1] for v in pm.values()):
                fails.append('PORTTEST under MP/M found differences')
    if writes:
        fails.append('CFTEST or PORTTEST wrote to the card')
    if b.sys_bad:
        fails.append(str(b.sys_bad))
    for f in fails:
        print('FAIL: %s' % f)
    extra = ''
    if a.cf_irq_fault:
        extra = ', %d CF reads forced to 00H (%d mispredicted)' % (b.cf_faults,
                                                                    b.cf_fault_miss)
    print('%s (%s): %d instructions, %d timer ticks%s, %.0f s'
          % ('FAIL' if fails else 'PASS', tag, t.instr, b.ticks, extra, time.time() - t0))
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
