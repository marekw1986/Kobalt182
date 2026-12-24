# Hardware tests for the MP/M II port (Kobalt182)

On the POLON 7880 the same XIOS failed because a read from the CF data
register returned 00H when an interrupt request arrived during that IN.
CP/M runs with interrupts off and never showed it.  These tests look for
that fault, and anything like it, on the Kobalt182.

| Program | Runs under | What it does |
|---|---|---|
| `CFTEST [n] [A]` | CP/M 2.2 only (refuses under MP/M) | Reads 32 sectors into a reference copy with interrupts off, then reads them `n` more times (default 48) in three modes and compares every byte: **1** the XIOS read loop (`cf_mpm.asm`, the same code) with PRT0 interrupting at the MP/M tick rate, **2** the same with interrupts off, **3** DRQ polled before every byte, interrupts on. Prints, per mode, bad sectors, bad bytes, read errors, the first bad byte (LBA, offset, expected, read) and the number of PRT0 interrupts. Reads only. |
| `PORTTEST [s]` | CP/M and MP/M | Sets nothing up. Reads four registers that do not change, `s` seconds each (default 60), 32 reads per loop as `IN0 / CP / CALL NZ`, and counts reads that differ from the first: the CF status register, ESCC B RR12, the Z180 CBAR (internal, no bus cycle) and a RAM byte (control). |
| `diag.img` (`../diag`) | boot image | RAM address and data lines, the whole 512K. MP/M's user banks are at 10000H-6FFFFH, which CP/M never uses. |

By default CFTEST reads the first 32 sectors of partition 1 (the CP/M boot
sectors and the start of the directory). `CFTEST 48 A` reads LBA 0-31
instead, but on most cards LBA 1-31 hold only zeros, and a byte that reads
as 00H cannot be told from a good one there. CFTEST prints how many
reference bytes are 00H.

## Building

    make test-image        # mpm-test.img = mpm.img + TEST_TOOLS
    make test-hw           # both tests in the simulator, without and with the fault

`mpm.img` is not changed. The programs are assembled with the same
`CPU_HZ` and `TICKS` as the XIOS. `build/hwtest/*.HEX` are Intel HEX copies.

The simulator option `--cf-irq-fault` (`tools/sim/hwtest.py`,
`tools/sim/mpmtest.py`) models the POLON fault: when an interrupt is
acknowledged right after an IN from the CF card, that IN reads 00H (the
card still moves on to the next byte).

## Board procedure

Write `mpm-test.img` to partition 1 of the card (`dd ... of=/dev/sdX1`,
no `seek`). Log the console to a file for each step.

**Rules for the console.** Wait for each prompt before typing: the console
is polled, and characters typed while a program is busy with the disk can
be lost. Under MP/M, `^C` may not stop a CP/M program.

### Under CP/M 2.2 (cold boot, `A>`)

1. **diag** (separate image, `../diag/diag.img`): run it once before
   writing `mpm-test.img`. All steps must pass, the full 512K test too.
2. `CFTEST` - about a minute.
   Expected: all three modes `OK`; mode 1 and 3 count PRT0 interrupts
   (about 50 per second of run time), mode 2 counts none.
   If modes 1 and 3 show bad bytes and mode 2 does not: this is the POLON
   fault. Note the first bad byte; *read* is most likely `00`.
3. `PORTTEST` - about nine minutes (the loops run about 2.2 times slower
   than the program's estimate, so each "60 s" register takes about 130 s). Expected: `different 0` everywhere.
   CF status should be `50` (ready, seek complete).
4. `PIP X.DAT=ZORK1.DAT[V]` - 84K, larger than PIP's buffer.
   Then `ERA X.DAT`.

### Under MP/M II (`MPMLDR`, `0A>`)

5. PIP with verify, one file of each size, each followed by `ERA X.*`:

        PIP X.TXT=TEST.TXT[V]        1 record
        PIP X.ASM=DEBLOCK.ASM[V]     10K
        PIP X.COM=MBASIC.COM[V]      24K
        PIP X.COM=ADV.COM[V]         36K
        PIP X.DAT=ADVT.DAT[V]        68K
        PIP X.DAT=ZORK1.DAT[V]       84K

   Expected: no `VERIFY ERROR`, `DISK WRITE`, `CLOSE FILE` or
   `INVALID FORMAT`.
6. `DIR` three times. Compare the three listings byte for byte in the log
   (on POLON one character differed).
7. `STAT`, `MPMSTAT`, `MBASIC` then `PRINT 2^10` (expect `1024`),
   `SYSTEM`.
8. Zork: `ZORK1`, a few moves (`OPEN MAILBOX`, `TAKE LEAFLET`), `SAVE`
   to `ZORK.SAV`, `QUIT`. Start `ZORK1` again, `RESTORE`, then
   `INVENTORY`: the leaflet must be there.
9. `PORTTEST` - about nine minutes, ticks running. Nothing else may use the
   disk meanwhile. Expected: `different 0` everywhere. A non-zero CF
   status count with clean ESCC/CBAR/RAM counts points at the CF interface.
   (With NCONS=2 the XIOS polls ESCC B, so its count means nothing then.)
10. `TOD` twice, about 60 s apart by a wall clock. The difference must be
    60 s; if not, `CPU_HZ`/`TICKS` in the Makefile are wrong
    (CPU_HZ = PHI; the console's baud rate gives it: PHI = 32 x baud x
    (TC + 2) for ESCC time constant TC, i.e. 12.6 MHz for 9600 with TC 39).
11. Only with NCONS=2: PIP on both consoles at the same time (step 5's
    84K copy, to different names), then compare with `PIP ...[V]` / DIR.

### Sending a small .COM without rewriting the card

1. Under CP/M: `PIP X.HEX=CON:`.  Under MP/M wait at least 5 s after
   starting PIP before sending, or the first record is lost.
2. Send `build/hwtest/X.HEX` as text, one character every 30 ms, then
   `^Z`.
3. `LOAD X`, then `X`.

