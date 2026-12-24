# MP/M II V2.1 for Kobalt182 (Z80182)

This directory builds banked MP/M II for the board. It produces:

| File         | What it is                                                     |
|--------------|----------------------------------------------------------------|
| `MPMLDR.COM` | DRI MPMLDR with the Kobalt182 LDRBIOS. Run it under CP/M 2.2   |
| `MPM.SYS`    | The generated system image. MPMLDR loads it                    |
| `SYSTEM.DAT` | The system data page, for reference or for a later GENSYS run  |
| `mpm.img`    | An 8 MB CP/M partition: the CP/M boot tracks, `../filesystem`, MP/M and the DRI utilities |

## Usage

```bash
make            # downloads dist/ on first use, builds MPMLDR.COM + MPM.SYS
make image      # mpm.img (also rebuilds ../cpm22.bin)
make test       # boots mpm.img in the Z180 simulator and checks the result
make test-image # mpm-test.img: mpm.img plus the hardware tests (hwtest/)
make test-hw    # runs the hardware tests in the simulator, also with an injected fault
make map        # prints the MP/M memory map
make clean      # build results; distclean also removes dist/
```

Board settings, which are passed to both the XIOS and GENSYS:

| Variable | Default    | Meaning                                                  |
|----------|------------|----------------------------------------------------------|
| `CPU_HZ` | `12500000` | Z180 PHI clock. Sets the PRT0 tick rate and the ESCC B divisor |
| `TICKS`  | `50`       | System ticks per second                                  |
| `NCONS`  | `1`        | 1 = ESCC A; 2 = ESCC A and ESCC B                        |
| `BAUDB`  | `9600`     | ESCC B baud rate. Channel A keeps the boot loader's setting |
| `NBANKS` | `7`        | Number of 48K user banks                                 |
| `COMMON` | `C0`       | Common memory base page                                  |
| `RSPS`   | `ABORT SCHED SPOOL MPMSTAT` | Resident system processes to include    |

Example: `make NCONS=2 CPU_HZ=18432000 image`. A change to a setting triggers a full rebuild. All other GENSYS answers are in `gensys.cfg`.

Tools needed: `asl` and `p2bin` (Macro Assembler AS), `python3`, `curl`, `unzip`, and cpmtools (`mkfs.cpm`, `cpmcp`, `cpmchattr`, using the `polon-2k-8m` diskdef).

## Booting

1. Write `mpm.img` to the first partition of the CF card. It is a complete replacement for the CP/M disk A:, boot tracks included. Alternatively, copy only `MPMLDR.COM` and `MPM.SYS` to your existing A:.
2. Boot CP/M as usual and type `MPMLDR`.
3. The `0A>` prompt appears on ESCC A. Console 1, if you configured it, starts in user 1.

The DRI `.PRL` and `.COM` utilities are in user 0 with the SYS attribute set, so you can run them from any user area.

## How it is built

* `dist/`: holds the DRI `mpm2dist.zip` from cpm.z80.de. The build takes RESBDOS, XDOS, BNKBDOS, BNKXDOS, TMP, the RSPs/BRSs and MPMLDR from it, unmodified.
* `bnkxios_z180.asm`: the banked XIOS. It is assembled twice, at 0000h and at 0100h, and `tools/mkspr.py` diffs the two images into `BNKXIOS.SPR` (the GENMOD method).
* `ldrbios_z180.asm`: the LDRBIOS at 1700h. It is appended to the first 1600h bytes of DRI `MPMLDR.COM`.
* `tools/gensys.py`: a port of GENSYS.PLM that runs on the host. Given the same `SYSTEM.DAT`, it reproduces the Altos MPM.SYS byte for byte, apart from the serial number. `--map` prints the layout.
* `cf_mpm.asm`: CF ATA PIO in LBA mode, 512-byte block I/O.

## Design

**Memory.** The Z180 MMU uses CBAR = `C0h`, so 0000–BFFF is the bank area and C000–FFFF is common memory. CBR is always 0. Bank 0 (BBR = 00h) is the system bank. User bank *n* is BBR = `10h + (n-1)*0Ch`, so the seven 48K banks run from 10000h to 6FFFFh. SYSTEMINIT sets RAMUBR to 7Fh, which opens all 512K of RAM (CP/M leaves only 64K open). The default map (`make map`):

```
SYSDAT FF00  TMPD FE00  stacks FC00  XIOSJMP FB00  RESBDOS EF00  XDOS CD00
RSPs C900-CCFF   BNKXIOS B900 (common part from C373)   BNKBDOS 9600
BNKXDOS 9400   TMP 9000   BRSs 7500-8FFF   locks/console 7100
system bank 0: 7100-BFFF    user banks 1..7: 0000-BFFF
```

Common memory holds the XIOS entry points for console, memory, clock and XFER, plus the interrupt handler, the DPHs/DPB, DIRBUF and the 512-byte disk block buffer. The disk code itself (CF, MBR, cache) runs in bank 0. XFER copies data to and from user banks with SWTUSER, LDIR and SWTSYS.

**Interrupts and clock.** The board runs in IM2 with the Z180 internal vectors (I and IL). PRT0 generates TICKS interrupts per second. Each tick sets flag 1, every TICKS-th tick sets flag 2 (one second), and the handler then dispatches through PDISP when preemption is allowed. The TCR TOC bits stay at 0 because TOUT shares its pin with A18.

**Consoles.** Console 0 is ESCC A and console 1 is ESCC B. Both are polled: CONIN and CONOUT call XDOS poll (function 131) through POLLDEVICE. The IDLE entry is empty, so the dispatcher runs whenever the system is idle.

**Disks.** A: to D: are the four MBR partitions, with the same DPB as the CP/M BIOS. Writes are deferred through a single 512-byte block cache, and SETDMA FFFFh flushes it, as the MP/M XIOS interface specifies. Directory checksums are enabled (CKS 8000h, a non-removable disk).

## Simulator

`tools/sim/` contains a Z80/Z180 core and a model of the board: MMU, RAM chip select, PRT0, ESCC A/B and a CF card. `make test` boots `../cpm22.bin` from an image built from `mpm.img`, starts MPMLDR, and then runs PIP with verify, ERA, DUMP and TOD. With `NCONS=2` it also runs PIP on both consoles at once. It then checks the resulting files on the image. To see the console output, add `--verbose`:

```bash
python3 tools/sim/mpmtest.py --verbose mpm.img ../cpm22.bin
```

`--cf-irq-fault` makes an IN from the CF card read 00H when an interrupt is acknowledged right after it, the fault found on the POLON 7880. The hardware tests and the procedure for the board are in [hwtest/README.md](hwtest/README.md).

## Known limitations

* With one console the system has been run on a Kobalt182: see [hwtest/README.md](hwtest/README.md) for the tests and the procedure.
* `CPU_HZ` must match the real PHI clock, or the system clock and ESCC B baud rate will be wrong. The default of 12.5 MHz matches the boot loader's 9600-baud setting.
* ESCC B (`NCONS=2`): the XIOS sets SCR bit 2, so the /TEND1//RTSB pin becomes /RTSB and RTS on the second serial port works (the boot loader and BIOS leave SCR at 60H/68H, where that pin is /TEND1). Bit 1 stays 0: ESCC channel B, not the 16550 MIMIC. Two consoles have only been run in the simulator; `NCONS` defaults to 1.
* The DPB uses DSM = 4063, carried over from the CP/M BIOS, but the cpmtools diskdef implies 4091 blocks. This is the existing CP/M layout and was left unchanged.
