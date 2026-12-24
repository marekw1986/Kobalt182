;**************************************************************
;*
;*  MP/M II banked XIOS (BNKXIOS) for the Kobalt182 (Z80182) board
;*
;*  Assembled twice with the AS macro assembler (asl), at RELOC=0000H
;*  and RELOC=0100H; tools/mkspr.py turns the two images into
;*  BNKXIOS.SPR (page relocatable).  Only whole addresses and the high byte of
;*  addresses (ADDR >> 8) may depend on the origin.
;*
;*  Memory (Z180 MMU, 512K RAM, ROM shadowed out):
;*    CBAR = COMMON:  logical 0000H..COMMON*256-1 is banked,
;*                    COMMON*256..FFFFH is Common Area 1 (CBR = 0,
;*                    i.e. the top of physical 00000H..0FFFFH)
;*    bank 0 (BBR = 00H): MP/M system bank, physical 00000H..
;*    bank n (n = 1..NBANKS): user TPA, BBR = BANKTAB[n]
;*
;*  Interrupts: IM 2, Z180 internal vectors (I + IL); only PRT0 is
;*  used, as the system tick (TICKS Hz) and one-second flag.
;*  Consoles: ESCC channel A (console 0) and, with NCONS = 2, ESCC
;*  channel B (console 1), polled through XDOS function 131.
;*  Disks A:..D: are the four primary MBR partitions of the CF card,
;*  in the same format as the CP/M 2.2 BIOS (8 MB, 512-byte blocks
;*  as tracks of four 128-byte sectors, 17 reserved tracks).
;*
;**************************************************************

        cpu     z180
        page    0

        include "../../common/definitions.asm"

;--------------------------------------------------------------
; Build parameters (override with asl -D name=value)
;--------------------------------------------------------------
        ifndef  RELOC
RELOC   equ     0000H           ; assembly origin (0000H / 0100H)
        endif
        ifndef  NCONS
NCONS   equ     1               ; consoles: 1 = ESCC A, 2 = ESCC A + B
        endif
        ifndef  TICKS
TICKS   equ     50              ; system ticks per second
        endif
        ifndef  CPU_HZ
CPU_HZ  equ     12500000        ; PHI, the Z180 system clock in Hz
        endif
        ifndef  NBANKS
NBANKS  equ     7               ; user banks (memory segments 1..7)
        endif
        ifndef  COMMON
COMMON  equ     0C0H            ; common memory base page (4K multiple)
        endif
        ifndef  BAUDB
BAUDB   equ     9600            ; ESCC channel B baud rate (NCONS = 2)
        endif

        if      (NCONS < 1) || (NCONS > 2)
        error   "NCONS must be 1 or 2"
        endif
        if      (COMMON & 0FH) <> 0
        error   "COMMON must be a multiple of 10H (4K Z180 MMU pages)"
        endif
        if      (NBANKS < 1) || (NBANKS > 7)
        error   "NBANKS must be 1..7"
        endif

PRT_RELOAD      equ     CPU_HZ / 20 / TICKS - 1         ; PRT clock = PHI/20
ESCCB_TC        equ     (CPU_HZ + 16 * BAUDB) / (32 * BAUDB) - 2  ; x16, rounded
        if      (PRT_RELOAD > 0FFFFH) || (PRT_RELOAD < 100)
        error   "PRT0 reload value out of range: check CPU_HZ and TICKS"
        endif

; physical 4K page of user bank 1 and the step between banks
BANK1   equ     10H                     ; 10000H: above the system's 64K
BSTEP   equ     COMMON >> 4             ; size of the banked area in 4K pages
        if      BANK1 + NBANKS * BSTEP > 80H
        error   "user banks do not fit in 512K of RAM"
        endif

; XDOS functions and poll device numbers
XD_POLL         equ     131
XD_FLAGSET      equ     133
PLCO0           equ     0               ; console 0 output ready
PLCI0           equ     1               ; console 0 input ready
PLCO1           equ     2               ; console 1 output ready
PLCI1           equ     3               ; console 1 input ready
NPOLL           equ     2 * NCONS

; disks
NDISKS          equ     4
DSM_VAL         equ     4063            ; as in the CP/M 2.2 BIOS
ALVSIZ          equ     (DSM_VAL / 8) + 2

; TCR (timer control) bits
TCR_TIE0        equ     10H
TCR_TDE0        equ     01H

;**************************************************************
;*  BIOS / XIOS jump table (copied by GENSYS to the XIOSJMP TBL page)
;**************************************************************
        org     RELOC

        JP      COMMONBASE
        JP      WBOOT
        JP      CONST
        JP      CONIN
        JP      CONOUT
        JP      LIST
        JP      PUNCH
        JP      READER
        JP      HOME
        JP      SELDSK
        JP      SETTRK
        JP      SETSEC
        JP      SETDMA
        JP      READ
        JP      WRITE
        JP      LISTST
        JP      SECTRAN
        JP      SELMEMORY
        JP      POLLDEVICE
        JP      STARTCLOCK
        JP      STOPCLOCK
        JP      EXITREGION
        JP      MAXCONSOLE
        JP      SYSTEMINIT
        DB      0, 0, 0                 ; IDLE: none, XDOS idles by dispatching

;**************************************************************
;*
;*  B A N K E D   P A R T  (system bank 0 only)
;*
;*  The disk entry points are called by the banked BDOS with bank 0
;*  switched in.  Data moves to/from the caller's DMA buffer through
;*  XFER in common memory.
;*
;**************************************************************

HOME:   LD      BC, 0
SETTRK: LD      (SEKTRK), BC
        RET

SETSEC: LD      (SEKSEC), BC
        RET

SECTRAN:
        LD      H, B                    ; no skew
        LD      L, C
        RET

SETDMA: LD      A, B
        AND     C
        INC     A
        JR      Z, SETDMA_FLUSH         ; BC = FFFFH: flush buffers
        LD      (DMAADR), BC
        RET
SETDMA_FLUSH:
        CALL    FLUSH
        OR      A
        RET     Z
        POP     HL                      ; error: drop our return address
        LD      A, 1                    ; and return the error code
        RET

; C = drive.  Returns HL = DPH, or 0000H for a missing drive.
SELDSK: LD      HL, 0
        LD      A, C
        CP      NDISKS
        RET     NC
        LD      (SEKDSK), A
        CALL    PARTPTR                 ; HL -> partition start LBA
        LD      A, (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        LD      HL, 0
        RET     Z                       ; no such partition
        LD      A, (SEKDSK)
        LD      L, A
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        LD      DE, DPBASE
        ADD     HL, DE
        RET

READ:   CALL    SEKLBA
        CALL    GETBLK
        OR      A
        JR      NZ, RWERR
        CALL    SECOFF                  ; HL -> sector in BLKDAT
        LD      DE, (DMAADR)
        CALL    XFER                    ; BLKDAT -> user DMA
        XOR     A
        RET
RWERR:  LD      A, 1
        RET

; C = 0 deferred, 1 immediate (directory), 2 deferred first sector of
; a new block, 3 immediate first sector of a new block
WRITE:  LD      A, C
        LD      (WRTYPE), A
        CALL    SEKLBA
        LD      A, (WRTYPE)
        CP      2
        JR      NC, WR_NEW
WR_OLD: CALL    GETBLK                  ; pre-read the 512-byte block
        OR      A
        JR      NZ, RWERR
WR_COPY:
        CALL    SECOFF
        EX      DE, HL                  ; DE -> sector in BLKDAT
        LD      HL, (DMAADR)
        CALL    XFER                    ; user DMA -> BLKDAT
        LD      A, 1
        LD      (DIRTY), A
        LD      A, (WRTYPE)
        AND     1
        RET     Z                       ; deferred: done (A = 0)
        CALL    FLUSH                   ; immediate: write it now
        OR      A
        RET     Z
        JR      RWERR
; C = 2/3: the write allocated a new 2K block. Only its first record
; proves that nothing of the block is on the card yet (CP/M 2.2's BDOS 40
; zero-fills the block, then writes its record with C = 2), so any other
; record takes the normal pre-read path.
WR_NEW: LD      A, (SEKSEC)
        AND     3
        JR      NZ, WR_OLD              ; not the first record of a CF block
        LD      A, (SEKTRK)
        SUB     DPB_OFF & 0FFH
        AND     BLS_CF - 1
        JR      NZ, WR_OLD              ; not the first CF block of a 2K block
        CALL    BUFHIT                  ; block already buffered?
        JR      Z, WR_COPY
        CALL    FLUSH                   ; write back the old block
        OR      A
        JR      NZ, RWERR
        LD      HL, BLKDAT              ; a new block holds no data yet:
        LD      (HL), 0E5H              ; no pre-read
        LD      DE, BLKDAT + 1
        LD      BC, 511
        LDIR
        CALL    SETBUF
        JR      WR_COPY

; HL -> PARTADDR[SEKDSK]
PARTPTR:
        LD      A, (SEKDSK)
        ADD     A, A
        ADD     A, A
        LD      E, A
        LD      D, 0
        LD      HL, PARTADDR
        ADD     HL, DE
        RET

; LBA = partition start + track
SEKLBA: CALL    PARTPTR
        LD      DE, (SEKTRK)
        LD      A, (HL)
        ADD     A, E
        LD      (LBA), A
        INC     HL
        LD      A, (HL)
        ADC     A, D
        LD      (LBA + 1), A
        INC     HL
        LD      A, (HL)
        ADC     A, 0
        LD      (LBA + 2), A
        INC     HL
        LD      A, (HL)
        ADC     A, 0
        LD      (LBA + 3), A
        RET

; HL -> 128-byte sector (SEKSEC & 3) inside BLKDAT
SECOFF: LD      A, (SEKSEC)
        AND     3
        LD      L, A
        LD      H, 0
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, HL
        LD      DE, BLKDAT
        ADD     HL, DE
        LD      BC, 128
        RET

; Z if BLKDAT holds block LBA
BUFHIT: LD      A, (BUFVAL)
        OR      A
        JR      Z, BUFHIT_NO
        LD      HL, LBA
        LD      DE, BUFLBA
        LD      B, 4
BUFHIT1:
        LD      A, (DE)
        CP      (HL)
        RET     NZ
        INC     HL
        INC     DE
        DJNZ    BUFHIT1
        RET                             ; Z
BUFHIT_NO:
        INC     A                       ; NZ
        RET

; BLKDAT now holds block LBA
SETBUF: LD      HL, LBA
        LD      DE, BUFLBA
        LD      BC, 4
        LDIR
        LD      A, 1
        LD      (BUFVAL), A
        RET

; make BLKDAT hold block LBA.  A = 0 ok, 1 error
GETBLK: CALL    BUFHIT
        LD      A, 0
        RET     Z
        CALL    FLUSH
        OR      A
        RET     NZ
        LD      (BUFVAL), A             ; A = 0: buffer invalid while reading
        LD      HL, LBA
        CALL    CFRDBLK
        OR      A
        RET     NZ
        CALL    SETBUF
        XOR     A
        RET

; write back a dirty buffer.  A = 0 ok, 1 error (buffer stays dirty)
FLUSH:  LD      A, (BUFVAL)
        OR      A
        RET     Z
        LD      A, (DIRTY)
        OR      A
        RET     Z
        LD      HL, BUFLBA
        CALL    CFWRBLK
        OR      A
        RET     NZ
        LD      (DIRTY), A
        RET

; read the MBR, take the start LBAs of the four primary partitions.
; A = 0 ok, 1 no valid MBR (no drives then)
READMBR:
        LD      HL, PARTADDR
        LD      DE, PARTADDR + 1
        LD      BC, 15
        LD      (HL), 0
        LDIR
        LD      HL, ZEROLBA
        CALL    CFRDBLK
        OR      A
        JR      NZ, READMBR_BAD
        LD      HL, (BLKDAT + 510)
        LD      DE, 0AA55H
        OR      A
        SBC     HL, DE
        JR      NZ, READMBR_BAD
        LD      HL, BLKDAT + 446 + 8    ; first partition, start LBA
        LD      DE, PARTADDR
        LD      B, 4
READMBR1:
        PUSH    BC
        LD      BC, 4
        LDIR
        LD      BC, 12
        ADD     HL, BC
        POP     BC
        DJNZ    READMBR1
        XOR     A
        RET
READMBR_BAD:
        LD      A, 1
        RET

        include "cf_mpm.asm"

; banked data
ZEROLBA:        DB      0, 0, 0, 0
PARTADDR:       DS      16              ; partition start LBAs, A..D
SEKDSK:         DB      0
SEKTRK:         DW      0
SEKSEC:         DW      0
DMAADR:         DW      0080H
WRTYPE:         DB      0
LBA:            DS      4               ; block wanted
BUFLBA:         DS      4               ; block in BLKDAT
BUFVAL:         DB      0               ; BLKDAT valid
DIRTY:          DB      0               ; BLKDAT modified, not written

; allocation vectors (used by the banked BDOS only)
ALV0:           DS      ALVSIZ
ALV1:           DS      ALVSIZ
ALV2:           DS      ALVSIZ
ALV3:           DS      ALVSIZ

;**************************************************************
;*
;*  C O M M O N   P A R T  (must end up at or above COMMON*256;
;*  GENSYS checks it)
;*
;**************************************************************

COMMONBASE:
        JP      COLDSTART
SWTUSER:        JP      $-$             ; filled in by GENSYS
SWTSYS:         JP      $-$
PDISP:          JP      $-$
XDOS:           JP      $-$
SYSDAT:         DW      $-$

COLDSTART:
WBOOT:  LD      C, 0                    ; terminate process
        JP      XDOS

;--------------------------------------------------------------
; Character I/O.  D = console number.
;--------------------------------------------------------------
CONST:  LD      A, D
        OR      A
        JP      Z, PTSTI0
        if      NCONS > 1
        DEC     A
        JP      Z, PTSTI1
        endif
NOTRDY: XOR     A
        RET

CONIN:  LD      A, D
        OR      A
        JR      Z, CONIN0
        if      NCONS > 1
        DEC     A
        JR      Z, CONIN1
        endif
        LD      A, 1AH                  ; no such console: EOF
        RET
CONIN0: LD      C, XD_POLL
        LD      E, PLCI0
        CALL    XDOS                    ; wait for a character
        IN0     A, (ESCC_A_DATA)
        AND     7FH
        RET
        if      NCONS > 1
CONIN1: LD      C, XD_POLL
        LD      E, PLCI1
        CALL    XDOS
        IN0     A, (ESCC_B_DATA)
        AND     7FH
        RET
        endif

CONOUT: LD      A, D
        OR      A
        JR      Z, CONOUT0
        if      NCONS > 1
        DEC     A
        JR      Z, CONOUT1
        endif
        RET
CONOUT0:
        IN0     A, (ESCC_A_CTRL)
        AND     TxRDY_MASK
        JR      NZ, CONOUT0S
        PUSH    BC
        LD      C, XD_POLL
        LD      E, PLCO0
        CALL    XDOS                    ; wait until the transmitter is free
        POP     BC
        JR      CONOUT0
CONOUT0S:
        LD      A, C
        OUT0    (ESCC_A_DATA), A
        RET
        if      NCONS > 1
CONOUT1:
        IN0     A, (ESCC_B_CTRL)
        AND     TxRDY_MASK
        JR      NZ, CONOUT1S
        PUSH    BC
        LD      C, XD_POLL
        LD      E, PLCO1
        CALL    XDOS
        POP     BC
        JR      CONOUT1
CONOUT1S:
        LD      A, C
        OUT0    (ESCC_B_DATA), A
        RET
        endif

LIST:
PUNCH:  RET
READER: LD      A, 1AH
        RET
LISTST: XOR     A
        RET

;--------------------------------------------------------------
; POLLDEVICE: C = device.  A = 0FFH ready, 00H not ready.
; Called from the dispatcher: must not enable interrupts.
;--------------------------------------------------------------
POLLDEVICE:
        LD      A, C
        CP      NPOLL
        JR      NC, NOTRDY
        OR      A
        JR      Z, PTSTO0
        DEC     A
        JR      Z, PTSTI0
        if      NCONS > 1
        DEC     A
        JR      Z, PTSTO1
        JR      PTSTI1
        endif
PTSTO0: IN0     A, (ESCC_A_CTRL)
        AND     TxRDY_MASK
        JR      READY
PTSTI0: IN0     A, (ESCC_A_CTRL)
        AND     RxRDY_MASK
        JR      READY
        if      NCONS > 1
PTSTO1: IN0     A, (ESCC_B_CTRL)
        AND     TxRDY_MASK
        JR      READY
PTSTI1: IN0     A, (ESCC_B_CTRL)
        AND     RxRDY_MASK
        endif
READY:  RET     Z
        LD      A, 0FFH
        RET

;--------------------------------------------------------------
; SELMEMORY: BC -> memory descriptor (base, size, attrib, bank).
; Called with interrupts disabled; must not enable them.
;--------------------------------------------------------------
SELMEMORY:
        LD      HL, 3
        ADD     HL, BC
        LD      A, (HL)                 ; bank
SELBANK:                                ; A = bank number
        AND     07H
        LD      HL, BANKTAB
        ADD     A, L
        LD      L, A
        JR      NC, SELBANK1
        INC     H
SELBANK1:
        LD      A, (HL)
        OUT0    (BBR), A
        RET

STARTCLOCK:
        LD      A, 0FFH
        LD      (TICKN), A
        RET

STOPCLOCK:
        XOR     A
        LD      (TICKN), A
        RET

; enable interrupts unless an interrupt handler is running
EXITREGION:
        LD      A, (PREEMP)
        OR      A
        RET     NZ
        EI
        RET

MAXCONSOLE:
        LD      A, NCONS
        RET

;--------------------------------------------------------------
; Move BC bytes HL -> DE with the calling process's bank selected
; (one side is the user's DMA buffer, the other BLKDAT, in common).
;--------------------------------------------------------------
XFER:   PUSH    HL
        PUSH    DE
        PUSH    BC
        CALL    SWTUSER
        POP     BC
        POP     DE
        POP     HL
        LDIR
        JP      SWTSYS

;--------------------------------------------------------------
; SYSTEMINIT: called once, interrupts disabled, bank 0 selected.
;   C  = debugger restart number
;   DE = debugger entry point
;   HL = BIOS direct jump table address
;--------------------------------------------------------------
SYSTEMINIT:
        LD      (SI_HL), HL
        LD      (SI_DE), DE
        LD      A, C
        LD      (SI_RST), A

        ; RAM chip select over the whole 512K (4K steps, A19..A12)
        XOR     A
        OUT0    (RAMLBR), A
        LD      A, 7FH
        OUT0    (RAMUBR), A

        ; MMU: banked area 0000H..COMMON*256-1, common area 1 above it,
        ; mapped 1:1 onto physical 0C000H..0FFFFH (bank 0 = physical 0)
        XOR     A
        OUT0    (BBR), A
        OUT0    (CBR), A
        LD      A, COMMON                ; CA1 start | BA start (0)
        OUT0    (CBAR), A

        ; base page of every user bank: JP to the BIOS at 0000H and the
        ; debugger restart
        LD      B, 1
SI_BANK:
        LD      A, B
        CALL    SELBANK
        LD      A, 0C3H
        LD      (0000H), A
        LD      HL, (SI_HL)
        LD      (0001H), HL
        LD      A, (SI_RST)
        AND     07H
        JR      Z, SI_NORST
        ADD     A, A
        ADD     A, A
        ADD     A, A
        LD      L, A
        LD      H, 0
        LD      (HL), 0C3H
        INC     HL
        LD      DE, (SI_DE)
        LD      (HL), E
        INC     HL
        LD      (HL), D
SI_NORST:
        INC     B
        LD      A, B
        CP      NBANKS + 1
        JR      C, SI_BANK
        XOR     A
        CALL    SELBANK

        if      NCONS > 1
        CALL    INITESCCB
        endif

        ; disks
        XOR     A
        LD      (BUFVAL), A
        LD      (DIRTY), A
        CALL    READMBR
        OR      A
        JR      Z, SI_MBROK
        LD      HL, MSG_NOMBR
        CALL    PUTS0
SI_MBROK:

        ; interrupts: IM 2, Z180 internal vector table
        LD      A, VECTAB >> 8
        LD      I, A
        LD      A, VECTAB & 0E0H         ; IL: bits 7..5 of the table address
        OUT0    (IL), A
        IM      2
        XOR     A
        OUT0    (ITC), A                ; INT0..INT2 off (no external sources)

        ; PRT0: system tick
        LD      HL, PRT_RELOAD
        LD      A, L
        OUT0    (RLDR0L), A
        OUT0    (TMDR0L), A
        LD      A, H
        OUT0    (RLDR0H), A
        OUT0    (TMDR0H), A
        IN0     A, (TCR)
        AND     22H                     ; keep PRT1 settings, TOUT off (A18!)
        OR      TCR_TIE0 | TCR_TDE0
        OUT0    (TCR), A

        LD      HL, MSG_SIGNON
        JP      PUTS0                   ; MP/M enables interrupts on return

; polled string output on console 0 (used before MP/M runs only)
PUTS0:  LD      A, (HL)
        OR      A
        RET     Z
        LD      C, A
PUTS0W: IN0     A, (ESCC_A_CTRL)
        AND     TxRDY_MASK
        JR      Z, PUTS0W
        LD      A, C
        OUT0    (ESCC_A_DATA), A
        INC     HL
        JR      PUTS0

        if      NCONS > 1
; ESCC channel B: 8N1, x16, BAUDB baud, set up as the boot loader sets
; up channel A (WR9 is shared by both channels and left alone)
INITESCCB:
        ; SCR bit 1 = 0: ESCC channel B, not the 16550 MIMIC (TxDB, RxDB,
        ; /CTSB); bit 2 = 1: the /TEND1//RTSB//HRxRDY pin is /RTSB (with
        ; bit 2 = 0 it is /TEND1, and RTS on the second port stays off).
        ; The other pins bit 2 switches (/DTR//REQB, /W//REQB) are not
        ; connected on the Kobalt182.
        IN0     A, (SCR)
        AND     0FDH
        OR      04H
        OUT0    (SCR), A
        LD      HL, ESCCB_TAB
INITB1: LD      A, (HL)
        CP      0FFH
        RET     Z
        OUT0    (ESCC_B_CTRL), A
        INC     HL
        JR      INITB1
        endif

;--------------------------------------------------------------
; PRT0 interrupt: flag #1 every tick while a process is delayed,
; flag #2 once a second, then force a dispatch.  Uses no more of the
; interrupted stack than the interrupt itself plus AF.
;--------------------------------------------------------------
PRT0INT:
        LD      (SVDHL), HL
        POP     HL
        LD      (SVDRET), HL            ; interrupted PC
        PUSH    AF
        LD      HL, 0
        ADD     HL, SP
        LD      (SVDSP), HL
        LD      SP, INTSTK
        PUSH    DE
        PUSH    BC
        IN0     A, (TCR)                ; clear TIF0: read TCR,
        IN0     A, (TMDR0L)             ; then TMDR0L
        LD      A, 0FFH
        LD      (PREEMP), A
        LD      A, (TICKN)
        OR      A
        JR      Z, PRT0INT1
        LD      C, XD_FLAGSET
        LD      E, 1
        CALL    XDOS
PRT0INT1:
        LD      HL, CNTSEC
        DEC     (HL)
        JR      NZ, PRT0INT2
        LD      (HL), TICKS
        LD      C, XD_FLAGSET
        LD      E, 2
        CALL    XDOS
PRT0INT2:
        XOR     A
        LD      (PREEMP), A
        POP     BC
        POP     DE
        LD      HL, (SVDSP)
        LD      SP, HL
        POP     AF
        LD      HL, (SVDRET)
        PUSH    HL                      ; return to the interrupted code
        LD      HL, (PDISP + 1)
        PUSH    HL                      ; ... through the dispatcher
        LD      HL, (SVDHL)
        RET                             ; interrupts are enabled by PDISP

; any other internal interrupt (not enabled)
BADINT: EI
        RET

;--------------------------------------------------------------
; common data
;--------------------------------------------------------------
BANKTAB:
        DB      00H
        DB      BANK1 + 0 * BSTEP
        DB      BANK1 + 1 * BSTEP
        DB      BANK1 + 2 * BSTEP
        DB      BANK1 + 3 * BSTEP
        DB      BANK1 + 4 * BSTEP
        DB      BANK1 + 5 * BSTEP
        DB      BANK1 + 6 * BSTEP

        if      NCONS > 1
ESCCB_TAB:
        DB      04H, 44H                ; x16 clock, 1 stop bit, no parity
        DB      03H, 0C0H               ; Rx 8 bits
        DB      05H, 60H                ; Tx 8 bits
        DB      0BH, 56H                ; Rx/Tx clock = BRG
        DB      0CH, ESCCB_TC & 0FFH    ; BRG time constant low
        DB      0DH, ESCCB_TC >> 8      ; BRG time constant high
        DB      0EH, 62H                ; BRG source PCLK, DPLL off
        DB      0EH, 03H                ; BRG on
        DB      0FH, 00H                ; no external/status interrupts
        DB      00H, 10H                ; reset ext/status
        DB      00H, 10H
        DB      03H, 0C1H               ; Rx on
        DB      05H, 6AH                ; Tx on, RTS
        DB      0FFH
        endif

MSG_SIGNON:
        DB      CR, LF, "Kobalt182 Z80182 MP/M II XIOS", CR, LF, 0
MSG_NOMBR:
        DB      CR, LF, "XIOS: no partition table on the CF card", CR, LF, 0

TICKN:  DB      0                       ; a process is on the delay list
PREEMP: DB      0                       ; interrupt handler running
CNTSEC: DB      TICKS                   ; ticks until the next second
SVDHL:  DW      0
SVDRET: DW      0
SVDSP:  DW      0
SI_HL:  DW      0
SI_DE:  DW      0
SI_RST: DB      0

; interrupt stack (the XDOS flag set call runs on it)
        DS      64
INTSTK:

; Z180 internal interrupt vector table (32-byte aligned)
        align   32
VECTAB: DW      BADINT                  ; INT1
        DW      BADINT                  ; INT2
        DW      PRT0INT                 ; PRT channel 0
        DW      BADINT                  ; PRT channel 1
        DW      BADINT                  ; DMA channel 0
        DW      BADINT                  ; DMA channel 1
        DW      BADINT                  ; CSI/O
        DW      BADINT                  ; ASCI 0
        DW      BADINT                  ; ASCI 1

; disk parameter headers and block (must be in common memory)
DPBASE: DW      0, 0, 0, 0, DIRBUF, DPBLK, 0, ALV0
        DW      0, 0, 0, 0, DIRBUF, DPBLK, 0, ALV1
        DW      0, 0, 0, 0, DIRBUF, DPBLK, 0, ALV2
        DW      0, 0, 0, 0, DIRBUF, DPBLK, 0, ALV3

DPB_OFF equ     17                      ; reserved tracks
BLS_CF  equ     2048 / 512              ; CF blocks (tracks) per 2K block

DPBLK:  DW      4                       ; SPT: 4 x 128 bytes per 512-byte block
        DB      4                       ; BSH  (BLS = 2048)
        DB      15                      ; BLM
        DB      0                       ; EXM
        DW      DSM_VAL                 ; DSM
        DW      511                     ; DRM
        DB      0FFH                    ; AL0
        DB      00H                     ; AL1
        DW      8000H                   ; CKS: permanent drive, no checking
        DW      DPB_OFF                 ; OFF: reserved tracks

DIRBUF: DS      128                     ; directory buffer
BLKDAT: DS      512                     ; CF block buffer

; p2bin only writes bytes up to the last one assembled: end with an
; assembled byte so that DIRBUF and BLKDAT are part of the module size
; (GENSYS places the next module directly above this one).
XIOS_END:
        DB      0

        end
