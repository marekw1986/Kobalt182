#!/usr/bin/env python3
"""mpmtest.py - boot MP/M II on a simulated Kobalt182 and check it works.

The simulator (z180.py, kobalt.py) models what the XIOS and LDRBIOS use:
the Z180 core with IN0/OUT0, the MMU (CBAR/BBR/CBR), PRT0 interrupts in
IM 2, the Z80182 RAM chip select (RAMLBR/RAMUBR: only 64K until the XIOS
opens up 512K), the ESCC channels as polled serial ports and a CF card.
It is a test aid, not a cycle-exact emulator: timing is approximate.

The test puts the disk image into partition 1 of a CF card image, runs
the real CP/M 2.2 BIOS (cpm22.bin) from its cold start, types MPMLDR at
the CP/M prompt, waits for the MP/M prompt and then runs a session that
copies a file with PIP (deferred writes, user-bank DMA), runs a CP/M .COM
in a user bank and checks the files written to the card image.

  mpmtest.py mpm.img cpm22.bin [--consoles N] [--verbose]
"""

import argparse
import struct
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from kobalt import Board      # noqa: E402
from z180 import Trap         # noqa: E402

PART_LBA = 2048
PART_SECTORS = 16384          # 8 MB partition (polon-2k-8m)
DIR_OFFSET = 17 * 512         # 17 reserved tracks of 512 bytes


def make_cf(img):
    cf = bytearray((PART_LBA + PART_SECTORS + 64) * 512)
    mbr = bytearray(512)
    mbr[446 + 4] = 0x52
    mbr[446 + 8:446 + 12] = struct.pack('<I', PART_LBA)
    mbr[446 + 12:446 + 16] = struct.pack('<I', PART_SECTORS)
    mbr[510:512] = b'\x55\xaa'
    cf[0:512] = mbr
    cf[PART_LBA * 512:PART_LBA * 512 + len(img)] = img
    return cf


def read_file(part, name, user=0):
    """Read a file from a polon-2k-8m CP/M file system image."""
    base, ext = name.upper().split('.')
    want = (base.ljust(8) + ext.ljust(3)).encode()
    extents = []
    for i in range(512):
        e = part[DIR_OFFSET + i * 32:DIR_OFFSET + i * 32 + 32]
        if e[0] == user and bytes(c & 0x7F for c in e[1:12]) == want:
            extents.append(((e[14] << 5) | e[12], e))
    if not extents:
        return None
    data = bytearray()
    for _, e in sorted(extents):
        rc = e[15]
        blocks = [e[16 + 2 * k] | (e[17 + 2 * k] << 8) for k in range(8)]
        recs = bytearray()
        for b in blocks:
            if b:
                off = DIR_OFFSET + b * 2048
                recs += part[off:off + 2048]
        data += recs[:rc * 128]
    return bytes(data)


class Session:
    def __init__(self, board, verbose):
        self.b = board
        self.seen = {'A': 0, 'B': 0}
        self.verbose = verbose
        self.instr = 0

    def wait(self, ch, text, limit=40_000_000):
        s = self.b.ser[ch]
        start = self.instr
        while self.instr - start < limit:
            self.b.run(20000)
            self.instr += 20000
            pos = s.out.find(text.encode(), self.seen[ch])
            if pos >= 0:
                self.seen[ch] = pos + len(text)
                return True
        raise AssertionError('console %s: timeout waiting for %r; output ends:\n%s'
                             % (ch, text, s.out[-600:].decode('latin1')))

    def send(self, ch, text):
        self.b.ser[ch].inq.extend(text.encode())

    def cmd(self, ch, prompt, line):
        self.wait(ch, prompt)
        self.send(ch, line + '\r')


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('image')
    ap.add_argument('cpm')
    ap.add_argument('--consoles', type=int, default=1)
    ap.add_argument('--verbose', action='store_true')
    ap.add_argument('--cf-irq-fault', action='store_true',
                    help='an IN from the CF card reads 00H when an interrupt '
                         'is acknowledged right after it (POLON 7880 fault)')
    a = ap.parse_args(argv)

    img = Path(a.image).read_bytes()
    cf = make_cf(img)
    b = Board(cf, echo=a.verbose)
    b.cf_irq_fault = a.cf_irq_fault
    cpm = Path(a.cpm).read_bytes()
    b.ram[0xDC00:0xDC00 + len(cpm)] = cpm
    b.cpu.pc = 0xF200          # CP/M BIOS cold start
    b.cpu.sp = 0xFFDF
    t = Session(b, a.verbose)
    t0 = time.time()
    try:
        t.cmd('A', 'A>', 'MPMLDR')
        t.wait('A', 'MP/M II V2')
        t.cmd('A', '0A>', 'PIP COPY.SPR=BNKXIOS.SPR[V]')
        t.cmd('A', '0A>', 'ERA DUMP.PRL')
        t.cmd('A', '0A>', 'DUMP SYSTEM.DAT')          # DUMP.COM: a CP/M program
        t.wait('A', '0010 ')
        if a.consoles > 1:
            t.cmd('B', '1A>', 'USER 0')
            t.cmd('B', '0A>', 'PIP B.SPR=XDOS.SPR')
            t.cmd('A', '0A>', 'PIP A.SPR=BNKBDOS.SPR')
            t.wait('B', '0A>')
        t.cmd('A', '0A>', 'TOD')
        t.wait('A', '0A>')
    except (AssertionError, Trap) as e:
        print('\nFAIL: %s' % e)
        if a.cf_irq_fault:
            print('fault injection: %d CF reads forced to 00H' % b.cf_faults)
        return 1
    part = cf[PART_LBA * 512:(PART_LBA + PART_SECTORS) * 512]
    checks = [('COPY.SPR', 'BNKXIOS.SPR')]
    if a.consoles > 1:
        checks += [('B.SPR', 'XDOS.SPR'), ('A.SPR', 'BNKBDOS.SPR')]
    ok = True
    for new, old in checks:
        x, y = read_file(part, new), read_file(part, old)
        if x is None or x != y:
            print('FAIL: %s is not a copy of %s' % (new, old))
            ok = False
    if read_file(part, 'DUMP.PRL') is not None:
        print('FAIL: DUMP.PRL was not erased')
        ok = False
    # SCR: ROMs stay disabled (bit 3); with two consoles ESCC B (bit 1 = 0)
    # and its /RTSB pin (bit 2 = 1)
    if not b.scr & 0x08:
        print('FAIL: SCR = %02XH: ROM shadowing switched off' % b.scr)
        ok = False
    if a.consoles > 1 and (b.scr & 0x06) != 0x04:
        print('FAIL: SCR = %02XH: ESCC B /RTSB not selected' % b.scr)
        ok = False
    if b.sys_bad:
        print('FAIL: %s' % b.sys_bad)
        ok = False
    if a.cf_irq_fault:
        print('fault injection: %d CF reads forced to 00H (%d mispredicted)'
              % (b.cf_faults, b.cf_fault_miss))
    print('%s: %d instructions, %d timer ticks, %d CF reads, %d CF writes, %.0f s'
          % ('PASS' if ok else 'FAIL', t.instr, b.ticks, b.cf.reads, b.cf.writes,
             time.time() - t0))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
