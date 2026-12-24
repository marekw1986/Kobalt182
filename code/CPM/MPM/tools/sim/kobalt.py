"""Kobalt182 board model for testing: Z180 MMU, PRT0, Z80182 RAM chip
select (RAMLBR/RAMUBR), ESCC A/B (polled), CF card (ATA PIO, LBA)."""

import sys
from z180 import CPU, Trap

ESCC_PORTS = {0xE0: ('A', 'ctrl'), 0xE1: ('A', 'data'),
              0xE2: ('B', 'ctrl'), 0xE3: ('B', 'data')}


class Serial:
    def __init__(self, name):
        self.name = name
        self.out = bytearray()
        self.inq = bytearray()
        self.hold = 0          # instructions until the next input char

    def rx_ready(self):
        return bool(self.inq) and self.hold <= 0


class CF:
    def __init__(self, image):
        self.img = image
        self.regs = [0] * 8
        self.buf = None
        self.pos = 0
        self.mode = None
        self.reads = 0
        self.writes = 0
        self.err = 0

    def lba(self):
        r = self.regs
        return r[3] | (r[4] << 8) | (r[5] << 16) | ((r[6] & 0x0F) << 24)

    def inp(self, reg):
        if reg == 0:
            if self.mode == 'r' and self.buf is not None:
                v = self.buf[self.pos]
                self.pos += 1
                if self.pos >= 512:
                    self.mode = None
                return v
            return 0xFF
        if reg == 7:
            st = 0x50
            if self.mode in ('r', 'w'):
                st |= 0x08
            if self.err:
                st |= 0x01
            return st
        if reg == 1:
            return 0x04 if self.err else 0
        return self.regs[reg]

    def out(self, reg, v):
        if reg == 0:
            if self.mode == 'w':
                self.buf[self.pos] = v
                self.pos += 1
                if self.pos >= 512:
                    off = self.wlba * 512
                    self.img[off:off + 512] = self.buf
                    self.writes += 1
                    self.mode = None
            return
        if reg == 7:
            self.err = 0
            if v == 0x20:
                l = self.lba()
                if (l + 1) * 512 > len(self.img) or (self.regs[6] & 0xE0) != 0xE0:
                    self.err = 1
                    return
                self.buf = bytearray(self.img[l * 512:(l + 1) * 512])
                self.pos = 0
                self.mode = 'r'
                self.reads += 1
            elif v == 0x30:
                l = self.lba()
                if (l + 1) * 512 > len(self.img):
                    self.err = 1
                    return
                self.wlba = l
                self.buf = bytearray(512)
                self.pos = 0
                self.mode = 'w'
            else:
                pass
            return
        self.regs[reg] = v


class Board:
    def __init__(self, cfimage, echo=True):
        self.ram = bytearray(0x80000)       # 512K
        self.ioreg = [0] * 64
        self.ioreg[0x3A] = 0xF0              # CBAR reset value
        self.ramlbr = 0x00
        self.ramubr = 0x0F                   # as the CP/M BIOS leaves it (64K)
        self.scr = 0x68                      # SCR (EFH), as the CP/M BIOS leaves it
        self.map = [0] * 16
        self.update_mmu()
        self.cf = CF(cfimage)
        self.ser = {'A': Serial('A'), 'B': Serial('B')}
        self.cpu = CPU(self)
        self.echo = echo
        # PRT0
        self.tmdr0 = 0xFFFF
        self.rldr0 = 0xFFFF
        self.prt_acc = 0
        self.tif0 = False
        self.tif0_seen = False
        self.ticks = 0
        self.bad_ram = 0
        self.sys_bad = []
        # Fault injection (the POLON 7880 fault): an IN from the CF card
        # reads 00H when an interrupt is acknowledged right after it.  The
        # byte is still taken from the card.  run() decides before each
        # instruction whether the PRT0 interrupt will be taken after it.
        self.cf_irq_fault = False
        self.irq_after = False
        self.cf_in_seen = False
        self.cf_faults = 0          # CF reads forced to 00H
        self.cf_fault_miss = 0      # prediction errors (should stay 0)

    # ---------------- MMU
    def update_mmu(self):
        cbar = self.ioreg[0x3A]
        ca1 = cbar >> 4
        ba = cbar & 0x0F
        cbr = self.ioreg[0x38]
        bbr = self.ioreg[0x39]
        for pg in range(16):
            if pg >= ca1:
                self.map[pg] = cbr << 12
            elif pg >= ba:
                self.map[pg] = bbr << 12
            else:
                self.map[pg] = 0

    def phys(self, a):
        return (a + self.map[a >> 12]) & 0xFFFFF

    def ram_ok(self, p):
        pg = p >> 12
        return self.ramlbr <= pg <= self.ramubr and p < 0x80000

    def rd(self, a):
        p = (a + self.map[a >> 12]) & 0xFFFFF
        if p < 0x10000 or self.ram_ok(p):
            return self.ram[p & 0x7FFFF]
        self.bad_ram += 1
        return 0xFF

    def wr(self, a, v):
        p = (a + self.map[a >> 12]) & 0xFFFFF
        if p < 0x10000 or self.ram_ok(p):
            self.ram[p & 0x7FFFF] = v
        else:
            self.bad_ram += 1

    # ---------------- I/O
    def inp(self, port):
        lo = port & 0xFF
        if port < 0x40:
            if lo == 0x10:            # TCR
                v = self.ioreg[0x10] & 0x33
                if self.tif0:
                    v |= 0x40
                    self.tif0_seen = True
                return v
            if lo == 0x0C:
                if self.tif0_seen:
                    self.tif0 = False
                    self.tif0_seen = False
                return self.tmdr0 & 0xFF
            if lo == 0x0D:
                return self.tmdr0 >> 8
            return self.ioreg[lo]
        if lo in ESCC_PORTS:
            ch, kind = ESCC_PORTS[lo]
            s = self.ser[ch]
            if kind == 'ctrl':
                return 0x04 | (0x01 if s.rx_ready() else 0)
            if s.inq:
                v = s.inq.pop(0)
                s.hold = 3000
                return v
            return 0
        if 0xA0 <= lo <= 0xA7:
            v = self.cf.inp(lo - 0xA0)
            if self.irq_after:
                self.cf_in_seen = True
                self.cf_faults += 1
                return 0x00
            return v
        if lo == 0xEF:
            return self.scr
        if lo == 0xE6:
            return self.ramubr
        if lo == 0xE7:
            return self.ramlbr
        return 0xFF

    def out(self, port, v):
        lo = port & 0xFF
        if port < 0x40:
            self.ioreg[lo] = v
            if lo in (0x38, 0x39, 0x3A):
                self.update_mmu()
            elif lo == 0x0E:
                self.rldr0 = (self.rldr0 & 0xFF00) | v
            elif lo == 0x0F:
                self.rldr0 = (self.rldr0 & 0x00FF) | (v << 8)
            elif lo == 0x0C:
                self.tmdr0 = (self.tmdr0 & 0xFF00) | v
            elif lo == 0x0D:
                self.tmdr0 = (self.tmdr0 & 0x00FF) | (v << 8)
            elif lo == 0x10 and (v & 0x0C):
                self.sys_bad.append('TCR TOC bits set (A18/TOUT!)')
            return
        if lo in ESCC_PORTS:
            ch, kind = ESCC_PORTS[lo]
            if kind == 'data':
                s = self.ser[ch]
                s.out.append(v)
                if self.echo:
                    sys.stdout.write(chr(v & 0x7F) if ch == 'A' and v else '')
                    sys.stdout.flush()
            return
        if 0xA0 <= lo <= 0xA7:
            self.cf.out(lo - 0xA0, v)
            return
        if lo == 0xEF:
            self.scr = v
            return
        if lo == 0xE6:
            self.ramubr = v
        elif lo == 0xE7:
            self.ramlbr = v

    # ---------------- run
    def run(self, n, cycles_per_t=1):
        cpu = self.cpu
        io = self.ioreg
        for _ in range(n):
            c0 = cpu.cycles
            if self.cf_irq_fault:
                # will PRT0 interrupt right after this instruction?  (an IN
                # takes 5 simulated cycles and does not change IFF1)
                tcr = io[0x10]
                self.irq_after = bool(
                    (tcr & 0x10) and cpu.iff1 and not cpu.halted and
                    (self.tif0 or ((tcr & 0x01) and self.tmdr0 == 0 and
                                   self.prt_acc + 5 >= 20)))
                self.cf_in_seen = False
            cpu.step()
            self.irq_after = False
            faulted = self.cf_in_seen
            self.cf_in_seen = False
            dt = cpu.cycles - c0
            for s in self.ser.values():
                if s.hold > 0:
                    s.hold -= 1
            # PRT0 counts PHI/20
            if io[0x10] & 0x01:
                self.prt_acc += dt
                while self.prt_acc >= 20:
                    self.prt_acc -= 20
                    if self.tmdr0 == 0:
                        self.tmdr0 = self.rldr0
                        self.tif0 = True
                        self.ticks += 1
                    else:
                        self.tmdr0 -= 1
            if cpu.ei_pending:
                cpu.ei_pending = False
                if faulted:
                    self.cf_fault_miss += 1
                continue
            if self.tif0 and (io[0x10] & 0x10) and cpu.iff1:
                vec = (cpu.i << 8) | (io[0x33] & 0xE0) | 0x04
                cpu.interrupt(vec)
            elif faulted:
                self.cf_fault_miss += 1
