"""Minimal Z80/Z180 CPU core for testing (documented instruction set,
Z180 extensions IN0/OUT0/TST/TSTIO/MLT/OTIM*, MMU done by the bus)."""

S, Z, Y, H, X, PV, N, C = 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01

SZ = [0] * 256
SZP = [0] * 256
for _i in range(256):
    SZ[_i] = (_i & (S | Y | X)) | (Z if _i == 0 else 0)
    p = bin(_i).count('1') % 2 == 0
    SZP[_i] = SZ[_i] | (PV if p else 0)


class Trap(Exception):
    pass


class CPU:
    def __init__(self, bus):
        self.bus = bus
        self.a = self.f = self.b = self.c = self.d = self.e = self.h = self.l = 0
        self.a_ = self.f_ = self.b_ = self.c_ = self.d_ = self.e_ = self.h_ = self.l_ = 0
        self.ix = self.iy = 0
        self.sp = 0
        self.pc = 0
        self.i = self.r = 0
        self.iff1 = self.iff2 = 0
        self.im = 0
        self.halted = False
        self.ei_pending = False
        self.cycles = 0

    # ---------------- memory helpers
    def rb(self, a):
        return self.bus.rd(a & 0xFFFF)

    def wb(self, a, v):
        self.bus.wr(a & 0xFFFF, v & 0xFF)

    def rw(self, a):
        return self.rb(a) | (self.rb(a + 1) << 8)

    def ww(self, a, v):
        self.wb(a, v)
        self.wb(a + 1, v >> 8)

    def fetch(self):
        v = self.bus.rd(self.pc)
        self.pc = (self.pc + 1) & 0xFFFF
        return v

    def fetchw(self):
        lo = self.fetch()
        return lo | (self.fetch() << 8)

    def push(self, v):
        self.sp = (self.sp - 2) & 0xFFFF
        self.ww(self.sp, v)

    def pop(self):
        v = self.rw(self.sp)
        self.sp = (self.sp + 2) & 0xFFFF
        return v

    # ---------------- register pairs
    def get_bc(self): return (self.b << 8) | self.c
    def get_de(self): return (self.d << 8) | self.e
    def get_hl(self): return (self.h << 8) | self.l

    def set_bc(self, v): self.b = (v >> 8) & 0xFF; self.c = v & 0xFF
    def set_de(self, v): self.d = (v >> 8) & 0xFF; self.e = v & 0xFF
    def set_hl(self, v): self.h = (v >> 8) & 0xFF; self.l = v & 0xFF

    def get_xy(self):          # HL / IX / IY by prefix
        if self.idx == 0: return self.get_hl()
        return self.ix if self.idx == 1 else self.iy

    def set_xy(self, v):
        v &= 0xFFFF
        if self.idx == 0: self.set_hl(v)
        elif self.idx == 1: self.ix = v
        else: self.iy = v

    def get_rp(self, p):       # BC DE HL SP
        if p == 0: return self.get_bc()
        if p == 1: return self.get_de()
        if p == 2: return self.get_xy()
        return self.sp

    def set_rp(self, p, v):
        v &= 0xFFFF
        if p == 0: self.set_bc(v)
        elif p == 1: self.set_de(v)
        elif p == 2: self.set_xy(v)
        else: self.sp = v

    def get_rp2(self, p):      # BC DE HL AF
        if p == 3: return (self.a << 8) | self.f
        return self.get_rp(p)

    def set_rp2(self, p, v):
        if p == 3:
            self.a = (v >> 8) & 0xFF; self.f = v & 0xFF
        else:
            self.set_rp(p, v)

    def addr_hl(self):
        """Address of the (HL)/(IX+d) operand; fetches d."""
        if self.idx == 0:
            return self.get_hl()
        d = self.fetch()
        if d > 127: d -= 256
        return ((self.ix if self.idx == 1 else self.iy) + d) & 0xFFFF

    def get_r(self, r, ea=None):
        if r == 7: return self.a
        if r == 0: return self.b
        if r == 1: return self.c
        if r == 2: return self.d
        if r == 3: return self.e
        if r == 6: return self.rb(ea if ea is not None else self.addr_hl())
        if self.idx == 0:
            return self.h if r == 4 else self.l
        v = self.ix if self.idx == 1 else self.iy
        return (v >> 8) if r == 4 else (v & 0xFF)

    def set_r(self, r, v, ea=None):
        v &= 0xFF
        if r == 7: self.a = v
        elif r == 0: self.b = v
        elif r == 1: self.c = v
        elif r == 2: self.d = v
        elif r == 3: self.e = v
        elif r == 6: self.wb(ea if ea is not None else self.addr_hl(), v)
        elif self.idx == 0:
            if r == 4: self.h = v
            else: self.l = v
        else:
            x = self.ix if self.idx == 1 else self.iy
            x = ((v << 8) | (x & 0xFF)) if r == 4 else ((x & 0xFF00) | v)
            if self.idx == 1: self.ix = x
            else: self.iy = x

    # plain (non-index) register access used by CB/ED forms
    def get_r0(self, r):
        save, self.idx = self.idx, 0
        v = self.get_r(r)
        self.idx = save
        return v

    def set_r0(self, r, v):
        save, self.idx = self.idx, 0
        self.set_r(r, v)
        self.idx = save

    def cond(self, y):
        f = self.f
        if y == 0: return not f & Z
        if y == 1: return f & Z
        if y == 2: return not f & C
        if y == 3: return f & C
        if y == 4: return not f & PV
        if y == 5: return f & PV
        if y == 6: return not f & S
        return f & S

    # ---------------- ALU
    def add8(self, b, cy=0):
        a = self.a
        r = a + b + cy
        self.f = SZ[r & 0xFF] | ((a ^ b ^ r) & H) | ((((a ^ ~b) & (a ^ r)) & 0x80) >> 5) | (r >> 8)
        self.a = r & 0xFF

    def sub8(self, b, cy=0, store=True):
        a = self.a
        r = a - b - cy
        f = (SZ[r & 0xFF] & ~(X | Y)) | ((a ^ b ^ r) & H) | ((((a ^ b) & (a ^ r)) & 0x80) >> 5) | N | (C if r < 0 else 0)
        if store:
            self.a = r & 0xFF
            f |= r & (X | Y)
        else:
            f |= b & (X | Y)
        self.f = f

    def alu(self, y, v):
        if y == 0: self.add8(v)
        elif y == 1: self.add8(v, self.f & C)
        elif y == 2: self.sub8(v)
        elif y == 3: self.sub8(v, self.f & C)
        elif y == 4:
            self.a &= v; self.f = SZP[self.a] | H
        elif y == 5:
            self.a ^= v; self.f = SZP[self.a]
        elif y == 6:
            self.a |= v; self.f = SZP[self.a]
        else:
            self.sub8(v, 0, False)

    def inc8(self, v):
        r = (v + 1) & 0xFF
        self.f = (self.f & C) | SZ[r] | (H if (v & 0xF) == 0xF else 0) | (PV if v == 0x7F else 0)
        return r

    def dec8(self, v):
        r = (v - 1) & 0xFF
        self.f = (self.f & C) | N | SZ[r] | (H if (v & 0xF) == 0 else 0) | (PV if v == 0x80 else 0)
        return r

    def add16(self, a, b):
        r = a + b
        self.f = (self.f & (S | Z | PV)) | (((a ^ b ^ r) >> 8) & H) | ((r >> 8) & (X | Y)) | (r >> 16)
        return r & 0xFFFF

    def adc16(self, b):
        a = self.get_hl()
        r = a + b + (self.f & C)
        self.f = ((r >> 8) & (S | X | Y)) | (Z if (r & 0xFFFF) == 0 else 0) | (((a ^ b ^ r) >> 8) & H) | \
            ((((a ^ ~b) & (a ^ r)) & 0x8000) >> 13) | (r >> 16)
        self.set_hl(r & 0xFFFF)

    def sbc16(self, b):
        a = self.get_hl()
        r = a - b - (self.f & C)
        self.f = ((r >> 8) & (S | X | Y)) | (Z if (r & 0xFFFF) == 0 else 0) | (((a ^ b ^ r) >> 8) & H) | \
            ((((a ^ b) & (a ^ r)) & 0x8000) >> 13) | N | (C if r < 0 else 0)
        self.set_hl(r & 0xFFFF)

    def rot(self, y, v):
        cy = self.f & C
        if y == 0:   r = ((v << 1) | (v >> 7)) & 0xFF; c = v >> 7
        elif y == 1: r = ((v >> 1) | (v << 7)) & 0xFF; c = v & 1
        elif y == 2: r = ((v << 1) | cy) & 0xFF; c = v >> 7
        elif y == 3: r = (v >> 1) | (cy << 7); c = v & 1
        elif y == 4: r = (v << 1) & 0xFF; c = v >> 7
        elif y == 5: r = (v >> 1) | (v & 0x80); c = v & 1
        elif y == 6: r = ((v << 1) | 1) & 0xFF; c = v >> 7
        else:        r = v >> 1; c = v & 1
        self.f = SZP[r] | c
        return r

    def daa(self):
        a = self.a
        f = self.f
        corr = 0
        cy = f & C
        if (f & H) or (a & 0xF) > 9:
            corr |= 0x06
        if cy or a > 0x99:
            corr |= 0x60
            cy = C
        if f & N:
            h = H if (f & H) and (a & 0xF) < 6 else 0
            a = (a - corr) & 0xFF
        else:
            h = H if (a & 0xF) > 9 else 0
            a = (a + corr) & 0xFF
        self.f = SZP[a] | h | (f & N) | cy
        self.a = a

    # ---------------- interrupts
    def interrupt(self, vector_addr):
        """Z180 internal (vectored) interrupt."""
        if self.halted:
            self.halted = False
        self.iff1 = self.iff2 = 0
        self.push(self.pc)
        self.pc = self.rw(vector_addr)

    # ---------------- execution
    def step(self):
        if self.halted:
            self.cycles += 4
            return
        self.idx = 0
        op = self.fetch()
        self.r = (self.r & 0x80) | ((self.r + 1) & 0x7F)
        self.cycles += 5
        while op in (0xDD, 0xFD):
            self.idx = 1 if op == 0xDD else 2
            op = self.fetch()
        if op == 0xCB:
            self.exec_cb()
        elif op == 0xED:
            self.idx = 0
            self.exec_ed()
        else:
            self.exec_main(op)

    def exec_main(self, op):
        x = op >> 6
        y = (op >> 3) & 7
        z = op & 7
        p = y >> 1
        q = y & 1
        if x == 1:
            if op == 0x76:
                self.halted = True
                return
            if y == 6 or z == 6:
                # LD (HL),r / LD r,(HL): H/L are not IXH/IXL here
                if y == 6:
                    ea = self.addr_hl()
                    self.wb(ea, self.get_r0(z))
                else:
                    ea = self.addr_hl()
                    self.set_r0(y, self.rb(ea))
                return
            self.set_r(y, self.get_r(z))
            return
        if x == 2:
            self.alu(y, self.get_r(z))
            return
        if x == 0:
            if z == 0:
                if y == 0: return
                if y == 1:
                    self.a, self.a_ = self.a_, self.a
                    self.f, self.f_ = self.f_, self.f
                    return
                d = self.fetch()
                if d > 127: d -= 256
                if y == 2:
                    self.b = (self.b - 1) & 0xFF
                    if self.b: self.pc = (self.pc + d) & 0xFFFF
                    return
                if y == 3 or self.cond(y - 4):
                    self.pc = (self.pc + d) & 0xFFFF
                return
            if z == 1:
                if q == 0: self.set_rp(p, self.fetchw())
                else: self.set_xy(self.add16(self.get_xy(), self.get_rp(p)))
                return
            if z == 2:
                if q == 0:
                    if p == 0: self.wb(self.get_bc(), self.a)
                    elif p == 1: self.wb(self.get_de(), self.a)
                    elif p == 2: self.ww(self.fetchw(), self.get_xy())
                    else: self.wb(self.fetchw(), self.a)
                else:
                    if p == 0: self.a = self.rb(self.get_bc())
                    elif p == 1: self.a = self.rb(self.get_de())
                    elif p == 2: self.set_xy(self.rw(self.fetchw()))
                    else: self.a = self.rb(self.fetchw())
                return
            if z == 3:
                self.set_rp(p, self.get_rp(p) + (1 if q == 0 else -1))
                return
            if z == 4 or z == 5:
                if y == 6:
                    ea = self.addr_hl()
                    v = self.rb(ea)
                    self.wb(ea, self.inc8(v) if z == 4 else self.dec8(v))
                else:
                    v = self.get_r(y)
                    self.set_r(y, self.inc8(v) if z == 4 else self.dec8(v))
                return
            if z == 6:
                if y == 6:
                    ea = self.addr_hl()
                    self.wb(ea, self.fetch())
                else:
                    self.set_r(y, self.fetch())
                return
            # z == 7
            a, f = self.a, self.f
            if y == 0:
                self.a = ((a << 1) | (a >> 7)) & 0xFF
                self.f = (f & (S | Z | PV)) | (self.a & (X | Y)) | (a >> 7)
            elif y == 1:
                self.a = ((a >> 1) | (a << 7)) & 0xFF
                self.f = (f & (S | Z | PV)) | (self.a & (X | Y)) | (a & 1)
            elif y == 2:
                self.a = ((a << 1) | (f & C)) & 0xFF
                self.f = (f & (S | Z | PV)) | (self.a & (X | Y)) | (a >> 7)
            elif y == 3:
                self.a = (a >> 1) | ((f & C) << 7)
                self.f = (f & (S | Z | PV)) | (self.a & (X | Y)) | (a & 1)
            elif y == 4:
                self.daa()
            elif y == 5:
                self.a = a ^ 0xFF
                self.f = (f & (S | Z | PV | C)) | H | N | (self.a & (X | Y))
            elif y == 6:
                self.f = (f & (S | Z | PV)) | (a & (X | Y)) | C
            else:
                self.f = ((f & (S | Z | PV | C)) | (H if f & C else 0) | (a & (X | Y))) ^ C
            return
        # x == 3
        if z == 0:
            if self.cond(y): self.pc = self.pop()
            return
        if z == 1:
            if q == 0:
                self.set_rp2(p, self.pop())
            elif p == 0:
                self.pc = self.pop()
            elif p == 1:
                self.b, self.b_ = self.b_, self.b
                self.c, self.c_ = self.c_, self.c
                self.d, self.d_ = self.d_, self.d
                self.e, self.e_ = self.e_, self.e
                self.h, self.h_ = self.h_, self.h
                self.l, self.l_ = self.l_, self.l
            elif p == 2:
                self.pc = self.get_xy()
            else:
                self.sp = self.get_xy()
            return
        if z == 2:
            nn = self.fetchw()
            if self.cond(y): self.pc = nn
            return
        if z == 3:
            if y == 0:
                self.pc = self.fetchw()
            elif y == 2:
                n = self.fetch()
                self.bus.out((self.a << 8) | n, self.a)
            elif y == 3:
                n = self.fetch()
                self.a = self.bus.inp((self.a << 8) | n)
            elif y == 4:
                v = self.rw(self.sp)
                self.ww(self.sp, self.get_xy())
                self.set_xy(v)
            elif y == 5:
                hl = self.get_hl()
                self.set_hl(self.get_de())
                self.set_de(hl)
            elif y == 6:
                self.iff1 = self.iff2 = 0
            elif y == 7:
                self.iff1 = self.iff2 = 1
                self.ei_pending = True
            return
        if z == 4:
            nn = self.fetchw()
            if self.cond(y):
                self.push(self.pc)
                self.pc = nn
            return
        if z == 5:
            if q == 0:
                self.push(self.get_rp2(p))
            else:  # p == 0 (CALL nn); DD/ED/FD handled earlier
                nn = self.fetchw()
                self.push(self.pc)
                self.pc = nn
            return
        if z == 6:
            self.alu(y, self.fetch())
            return
        self.push(self.pc)
        self.pc = y * 8

    def exec_cb(self):
        if self.idx:
            ea = self.addr_hl()
            op = self.fetch()
        else:
            op = self.fetch()
            ea = self.get_hl()
        x = op >> 6
        y = (op >> 3) & 7
        z = op & 7
        if self.idx or z == 6:
            v = self.rb(ea)
        else:
            v = self.get_r0(z)
        if x == 1:
            r = v & (1 << y)
            self.f = (self.f & C) | H | (SZP[r] & ~(X | Y)) | (v & (X | Y))
            if r == 0:
                self.f |= Z | PV
            return
        if x == 0:
            r = self.rot(y, v)
        elif x == 2:
            r = v & ~(1 << y)
        else:
            r = v | (1 << y)
        if self.idx or z == 6:
            self.wb(ea, r)
            if self.idx and z != 6:
                self.set_r0(z, r)
        else:
            self.set_r0(z, r)

    def exec_ed(self):
        op = self.fetch()
        x = op >> 6
        y = (op >> 3) & 7
        z = op & 7
        p = y >> 1
        q = y & 1
        bus = self.bus
        if x == 0:
            # Z180: IN0 r,(n) / OUT0 (n),r / TST r
            if z == 0:
                n = self.fetch()
                v = bus.inp(n)
                self.f = SZP[v] | (self.f & C)
                if y != 6: self.set_r0(y, v)
                return
            if z == 1:
                n = self.fetch()
                bus.out(n, self.get_r0(y) if y != 6 else 0)
                return
            if z == 4:
                v = self.a & (self.get_r0(y) if y != 6 else self.rb(self.get_hl()))
                self.f = SZP[v] | H
                return
            raise Trap('ED %02X at %04X' % (op, (self.pc - 2) & 0xFFFF))
        if x == 1:
            if z == 0:
                v = bus.inp(self.get_bc())
                self.f = SZP[v] | (self.f & C)
                if y != 6: self.set_r0(y, v)
                return
            if z == 1:
                bus.out(self.get_bc(), self.get_r0(y) if y != 6 else 0)
                return
            if z == 2:
                if q == 0: self.sbc16(self.get_rp(p))
                else: self.adc16(self.get_rp(p))
                return
            if z == 3:
                nn = self.fetchw()
                if q == 0: self.ww(nn, self.get_rp(p))
                else: self.set_rp(p, self.rw(nn))
                return
            if z == 4:
                if op == 0x44:
                    a = self.a
                    self.a = 0
                    self.sub8(a)
                    return
                if q == 1:   # MLT rr
                    v = self.get_rp(p)
                    self.set_rp(p, (v >> 8) * (v & 0xFF))
                    return
                if op == 0x64:   # TST n
                    v = self.a & self.fetch()
                    self.f = SZP[v] | H
                    return
                if op == 0x74:   # TSTIO n
                    v = bus.inp(self.c) & self.fetch()
                    self.f = SZP[v] | H
                    return
                raise Trap('ED %02X' % op)
            if z == 5:
                self.pc = self.pop()
                self.iff1 = self.iff2
                return
            if z == 6:
                self.im = (0, 0, 1, 2)[y & 3]
                return
            if y == 0: self.i = self.a
            elif y == 1: self.r = self.a
            elif y == 2:
                self.a = self.i
                self.f = (self.f & C) | SZ[self.a] | (PV if self.iff2 else 0)
            elif y == 3:
                self.a = self.r
                self.f = (self.f & C) | SZ[self.a] | (PV if self.iff2 else 0)
            elif y == 4:
                hl = self.get_hl()
                m = self.rb(hl)
                self.wb(hl, ((self.a << 4) | (m >> 4)) & 0xFF)
                self.a = (self.a & 0xF0) | (m & 0x0F)
                self.f = SZP[self.a] | (self.f & C)
            elif y == 5:
                hl = self.get_hl()
                m = self.rb(hl)
                self.wb(hl, ((m << 4) | (self.a & 0x0F)) & 0xFF)
                self.a = (self.a & 0xF0) | (m >> 4)
                self.f = SZP[self.a] | (self.f & C)
            elif op == 0x76:   # SLP
                self.halted = True
            return
        if x == 2 and z <= 3 and y >= 4:
            inc = 1 if (y & 1) == 0 else -1
            rep = y >= 6
            while True:
                hl = self.get_hl()
                if z == 0:     # LDI/LDD
                    v = self.rb(hl)
                    self.wb(self.get_de(), v)
                    self.set_de(self.get_de() + inc)
                    self.set_hl(hl + inc)
                    bc = (self.get_bc() - 1) & 0xFFFF
                    self.set_bc(bc)
                    self.f = (self.f & (S | Z | C)) | (PV if bc else 0)
                    if rep and bc:
                        self.cycles += 5
                        continue
                elif z == 1:   # CPI/CPD
                    v = self.rb(hl)
                    r = (self.a - v) & 0xFF
                    self.set_hl(hl + inc)
                    bc = (self.get_bc() - 1) & 0xFFFF
                    self.set_bc(bc)
                    self.f = (self.f & C) | N | (SZ[r] & ~(X | Y)) | ((self.a ^ v ^ r) & H) | (PV if bc else 0)
                    if rep and bc and r:
                        continue
                elif z == 2:   # INI/IND
                    v = bus.inp(self.get_bc())
                    self.wb(hl, v)
                    self.set_hl(hl + inc)
                    self.b = (self.b - 1) & 0xFF
                    self.f = N | (Z if self.b == 0 else 0) | (self.f & C)
                    if rep and self.b:
                        continue
                else:          # OUTI/OUTD
                    v = self.rb(hl)
                    self.b = (self.b - 1) & 0xFF
                    bus.out(self.get_bc(), v)
                    self.set_hl(hl + inc)
                    self.f = N | (Z if self.b == 0 else 0) | (self.f & C)
                    if rep and self.b:
                        continue
                return
        if x == 2 and z == 3 and y <= 3:
            # Z180 OTIM / OTDM / OTIMR / OTDMR
            inc = 1 if (y & 1) == 0 else -1
            while True:
                v = self.rb(self.get_hl())
                bus.out(self.c, v)
                self.set_hl(self.get_hl() + inc)
                self.c = (self.c + inc) & 0xFF
                self.b = (self.b - 1) & 0xFF
                self.f = N | (Z if self.b == 0 else 0)
                if y >= 2 and self.b:
                    continue
                return
        raise Trap('ED %02X at %04X' % (op, (self.pc - 2) & 0xFFFF))
