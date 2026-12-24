;**************************************************************
;*
;*  CFTEST - CF card read test with and without interrupts
;*  (Kobalt182, CP/M 2.2 only; reads only, never writes the card)
;*
;*  CFTEST [n] [A]
;*    n  passes per mode (default 48, 1..255)
;*    A  read LBA 0-31 of the card instead of the first 32 sectors
;*       of partition 1 (the default: the CP/M boot sectors and the
;*       start of the directory, which hold few 00H bytes, so a read
;*       that returns 00H shows up)
;*
;*  Reads 32 sectors into a reference copy with interrupts off, then
;*  reads them n more times in each mode and compares every byte:
;*    1  the XIOS read loop (cf_mpm.asm, the same code), interrupts on,
;*       PRT0 interrupting at the MP/M tick rate
;*    2  the same with interrupts off
;*    3  status polled (DRQ) before every data byte, interrupts on
;*
;*  Assemble with  -D CPU_HZ=...,TICKS=...  as the XIOS.
;*
;**************************************************************

        cpu     z180
        page    0

        include "../../../common/definitions.asm"

        ifndef  CPU_HZ
CPU_HZ  equ     12500000
        endif
        ifndef  TICKS
TICKS   equ     50
        endif
PRT_RELOAD      equ     CPU_HZ / 20 / TICKS - 1

NSEC    equ     32                      ; sectors in the test area
REF     equ     4000H                   ; reference copy, NSEC * 512 bytes
TCR_TIE0        equ     10H
TCR_TDE0        equ     01H

        org     0100H

START:  LD      SP, STACK
        CALL    PRINT
        DB      "CFTEST - CF read test with PRT0 interrupts", CR, LF, 0
        CALL    ISMPM
        JR      NZ, NOTMPM
        CALL    PRINT
        DB      "This test takes over the interrupts: run it under CP/M 2.2, "
        DB      "not MP/M.", CR, LF, 0
        JP      0

NOTMPM: CALL    GETARGS
        LD      A, H
        OR      A
        JR      NZ, BADARG
        LD      A, L
        OR      A
        JR      NZ, SETPASS
        LD      A, 48
SETPASS:
        LD      (NPASS), A
        LD      A, E
        CP      'A'
        JR      Z, ARGOK
        OR      A
        JR      Z, ARGOK
BADARG: CALL    PRINT
        DB      "usage: CFTEST [passes 1-255] [A = absolute LBA 0-31]", CR, LF, 0
        JP      0
ARGOK:  LD      (ABSLBA), A

        DI
        IN0     A, (ITC)                ; save what we change
        LD      (SVITC), A
        IN0     A, (TCR)
        LD      (SVTCR), A
        IN0     A, (IL)
        LD      (SVIL), A
        LD      A, I
        LD      (SVI), A

        ; base LBA: partition 1 from the MBR, or 0
        LD      HL, 0
        LD      (LBABASE), HL
        LD      (LBABASE + 2), HL
        LD      A, (ABSLBA)
        OR      A
        JR      NZ, HAVEBASE
        LD      HL, LBABASE                ; LBABASE = 0: the MBR
        CALL    CFRDBLK
        OR      A
        JP      NZ, REFERR
        LD      HL, (BLKDAT + 510)
        LD      DE, 0AA55H
        OR      A
        SBC     HL, DE
        JR      Z, MBROK
        CALL    PRINT
        DB      "No MBR on the card.", CR, LF, 0
        JP      QUIT
MBROK:  LD      HL, BLKDAT + 446 + 8
        LD      DE, LBABASE
        LD      BC, 4
        LDIR
HAVEBASE:
        CALL    PRINT
        DB      "Test area: LBA ", 0
        CALL    PRBASE
        CALL    PRINT
        DB      " +0..31, ", 0
        LD      HL, NPASS
        LD      A, (HL)
        LD      (NUMW), A
        XOR     A
        LD      (NUMW + 1), A
        LD      (NUMW + 2), A
        LD      (NUMW + 3), A
        LD      HL, NUMW
        CALL    PRDEC32
        CALL    PRINT
        DB      " passes per mode, PRT0 at ", 0
        LD      HL, TICKS
        LD      (NUMW), HL
        LD      HL, NUMW
        CALL    PRDEC32
        CALL    PRINT
        DB      " Hz", CR, LF, 0

        ; reference copy, interrupts off
        LD      HL, REF
        LD      (REFPTR), HL
        XOR     A
        LD      (SECNO), A
REF1:   CALL    SETLBA
        LD      HL, CURLBA
        CALL    CFRDBLK
        OR      A
        JP      NZ, REFERR
        LD      HL, BLKDAT
        LD      DE, (REFPTR)
        LD      BC, 512
        LDIR
        LD      (REFPTR), DE
        LD      HL, SECNO
        INC     (HL)
        LD      A, (HL)
        CP      NSEC
        JR      C, REF1
        ; count the 00H bytes: a 00H read is invisible there
        LD      HL, REF
        LD      BC, NSEC * 512
        LD      DE, 0
ZC1:    LD      A, (HL)
        OR      A
        JR      NZ, ZC2
        INC     DE
ZC2:    INC     HL
        DEC     BC
        LD      A, B
        OR      C
        JR      NZ, ZC1
        LD      (NUMW), DE
        LD      HL, 0
        LD      (NUMW + 2), HL
        CALL    PRINT
        DB      "Reference read: 16384 bytes, ", 0
        LD      HL, NUMW
        CALL    PRDEC32
        CALL    PRINT
        DB      " of them 00H", CR, LF, 0

        ; interrupts: IM 2, Z180 vectors at VECTAB, PRT0 at TICKS Hz
        LD      A, VECTAB >> 8
        LD      I, A
        LD      A, VECTAB & 0E0H
        OUT0    (IL), A
        IM      2
        XOR     A
        OUT0    (ITC), A                ; no INT0..INT2
        LD      HL, PRT_RELOAD
        LD      A, L
        OUT0    (RLDR0L), A
        OUT0    (TMDR0L), A
        LD      A, H
        OUT0    (RLDR0H), A
        OUT0    (TMDR0H), A
        LD      A, (SVTCR)
        AND     22H                     ; keep PRT1, TOUT off (A18!)
        OR      TCR_TIE0 | TCR_TDE0
        OUT0    (TCR), A

        ; mode 1: XIOS loop, interrupts on
        LD      HL, CFRDBLK
        LD      (RDVEC), HL
        LD      A, 1
        LD      (EIFLAG), A
        LD      HL, MSG_M1
        CALL    RUNMODE
        ; mode 2: XIOS loop, interrupts off
        XOR     A
        LD      (EIFLAG), A
        LD      HL, MSG_M2
        CALL    RUNMODE
        ; mode 3: polled before each byte, interrupts on
        LD      HL, POLLRD
        LD      (RDVEC), HL
        LD      A, 1
        LD      (EIFLAG), A
        LD      HL, MSG_M3
        CALL    RUNMODE

        CALL    PRINT
        DB      "Done.", CR, LF, 0
QUIT:   DI
        LD      A, (SVTCR)
        AND     3FH
        OUT0    (TCR), A
        LD      A, (SVITC)
        OUT0    (ITC), A
        LD      A, (SVIL)
        OUT0    (IL), A
        LD      A, (SVI)
        LD      I, A
        JP      0

REFERR: CALL    PRINT
        DB      "CF error reading the reference, LBA ", 0
        LD      HL, (CURLBA)
        CALL    PRHEX4
        CALL    CRLF
        JP      QUIT

; HL -> mode title.  Reads the test area NPASS times with the read
; routine RDVEC, interrupts on if EIFLAG, and prints the results.
RUNMODE:
        PUSH    HL
        LD      HL, STATS               ; clear the statistics
        LD      DE, STATS + 1
        LD      BC, STATSZ - 1
        LD      (HL), 0
        LDIR
        LD      HL, 0
        LD      (INTCNT), HL
        LD      A, (EIFLAG)
        OR      A
        JR      Z, RM0
        EI
RM0:    LD      A, 1
        LD      (PASSNO), A
RM1:    XOR     A
        LD      (SECNO), A
        LD      HL, REF
        LD      (REFPTR), HL
RM2:    CALL    SETLBA
        LD      HL, NREAD
        CALL    INC32
        LD      HL, CURLBA
        LD      IX, (RDVEC)
        CALL    CALLIX
        OR      A
        JR      Z, RM3
        LD      HL, NERR                ; read failed: no compare
        CALL    INC32
        JR      RM4
RM3:    CALL    CMPSEC
RM4:    LD      HL, (REFPTR)
        LD      DE, 512
        ADD     HL, DE
        LD      (REFPTR), HL
        LD      HL, SECNO
        INC     (HL)
        LD      A, (HL)
        CP      NSEC
        JR      C, RM2
        LD      A, (PASSNO)
        LD      HL, NPASS
        CP      (HL)
        JR      Z, RM5
        INC     A
        LD      (PASSNO), A
        JR      RM1
RM5:    DI
        LD      HL, (INTCNT)            ; interrupts during this mode
        LD      (NINT), HL
        LD      HL, 0
        LD      (INTCNT), HL
        ; results
        POP     HL
        CALL    PUTS
        CALL    PRINT
        DB      CR, LF, "  sector reads ", 0
        LD      HL, NREAD
        CALL    PRDEC32
        CALL    PRINT
        DB      ", PRT0 interrupts ", 0
        LD      HL, NINT
        CALL    PRDEC16
        CALL    PRINT
        DB      CR, LF, "  bad sectors ", 0
        LD      HL, NBADS
        CALL    PRDEC32
        CALL    PRINT
        DB      ", bad bytes ", 0
        LD      HL, NBADB
        CALL    PRDEC32
        CALL    PRINT
        DB      ", read errors ", 0
        LD      HL, NERR
        CALL    PRDEC32
        LD      A, (FIRST)
        OR      A
        JP      Z, RM9
        CALL    PRINT
        DB      CR, LF, "  first bad byte: LBA ", 0
        LD      HL, (FLBA + 2)
        CALL    PRHEX4
        LD      HL, (FLBA)
        CALL    PRHEX4
        CALL    PRINT
        DB      " offset ", 0
        LD      HL, (FOFF)
        CALL    PRHEX4
        CALL    PRINT
        DB      " expected ", 0
        LD      A, (FEXP)
        CALL    PRHEX2
        CALL    PRINT
        DB      " read ", 0
        LD      A, (FGOT)
        CALL    PRHEX2
        CALL    PRINT
        DB      " (pass ", 0
        LD      A, (FPASS)
        LD      L, A
        LD      H, 0
        LD      (NUMW), HL
        LD      HL, 0
        LD      (NUMW + 2), HL
        LD      HL, NUMW
        CALL    PRDEC32
        LD      A, ')'
        CALL    PUTC
RM9:    LD      HL, NBADS
        LD      A, (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        LD      HL, NERR
        OR      (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        JR      NZ, RM10
        CALL    PRINT
        DB      CR, LF, "  OK", 0
RM10:   JP      CRLF

CALLIX: JP      (IX)

; CURLBA = LBABASE + SECNO
SETLBA: LD      A, (SECNO)
        LD      HL, LBABASE
        LD      DE, CURLBA
        ADD     A, (HL)
        LD      (DE), A
        LD      B, 3
SL1:    INC     HL
        INC     DE
        LD      A, (HL)
        ADC     A, 0
        LD      (DE), A
        DJNZ    SL1
        RET

; compare BLKDAT with the reference sector at REFPTR
CMPSEC: XOR     A
        LD      (SECBAD), A
        LD      DE, BLKDAT
        LD      HL, (REFPTR)
        LD      BC, 512
CS1:    LD      A, (DE)
        CP      (HL)
        CALL    NZ, BADBYTE
        INC     HL
        INC     DE
        DEC     BC
        LD      A, B
        OR      C
        JR      NZ, CS1
        LD      A, (SECBAD)
        OR      A
        RET     Z
        LD      HL, NBADS
        JP      INC32

; A = byte read, (HL) = expected, DE -> byte in BLKDAT.  Keeps BC, DE, HL.
BADBYTE:
        PUSH    HL
        PUSH    DE
        PUSH    BC
        LD      (FGOT0), A
        LD      A, (HL)
        LD      (FEXP0), A
        LD      A, 1
        LD      (SECBAD), A
        LD      HL, NBADB
        CALL    INC32
        LD      A, (FIRST)
        OR      A
        JR      NZ, BB1
        INC     A
        LD      (FIRST), A
        LD      A, (FGOT0)
        LD      (FGOT), A
        LD      A, (FEXP0)
        LD      (FEXP), A
        LD      A, (PASSNO)
        LD      (FPASS), A
        EX      DE, HL                  ; FOFF = pointer - BLKDAT
        LD      DE, BLKDAT
        OR      A
        SBC     HL, DE
        LD      (FOFF), HL
        LD      HL, CURLBA
        LD      DE, FLBA
        LD      BC, 4
        LDIR
BB1:    POP     BC
        POP     DE
        POP     HL
        RET

; mode 3: HL -> LBA.  Waits for DRQ before each data byte.
; A = 0 ok, 1 error, 2 timeout.
POLLRD: CALL    CFSETLBA
        LD      A, 20H                  ; READ SECTOR(S)
        OUT0    (CFREG7), A
        EX      (SP), HL                ; > 400 ns before reading status
        EX      (SP), HL
        LD      DE, BLKDAT
        LD      BC, 512
PR1:    LD      HL, 0                   ; 65536 polls
PR2:    IN0     A, (CFREG7)
        BIT     7, A                    ; BSY: the other bits are not valid
        JR      NZ, PR3
        BIT     3, A                    ; DRQ
        JR      NZ, PR4
        BIT     0, A                    ; ERR
        JR      NZ, PRERR
PR3:    DEC     HL
        LD      A, H
        OR      L
        JR      NZ, PR2
        LD      A, 2
        RET
PR4:    IN0     A, (CFREG0)
        LD      (DE), A
        INC     DE
        DEC     BC
        LD      A, B
        OR      C
        JR      NZ, PR1
        JP      CFDONE
PRERR:  LD      A, 1
        RET

; print LBABASE as 8 hex digits
PRBASE: LD      HL, (LBABASE + 2)
        CALL    PRHEX4
        LD      HL, (LBABASE)
        JP      PRHEX4

;--------------------------------------------------------------
; PRT0 interrupt: count it, clear TIF0
;--------------------------------------------------------------
PRTINT: PUSH    AF
        PUSH    HL
        IN0     A, (TCR)                ; clear TIF0: read TCR,
        IN0     A, (TMDR0L)             ; then TMDR0L
        LD      HL, (INTCNT)
        INC     HL
        LD      (INTCNT), HL
        POP     HL
        POP     AF
        EI
        RETI

BADINT: EI
        RETI

        include "../cf_mpm.asm"
        include "util.asm"

MSG_M1: DB      "Mode 1: XIOS read loop, interrupts on", 0
MSG_M2: DB      "Mode 2: XIOS read loop, interrupts off", 0
MSG_M3: DB      "Mode 3: DRQ polled before every byte, interrupts on", 0

NPASS:  DB      48
ABSLBA: DB      0
EIFLAG: DB      0
RDVEC:  DW      0
SVITC:  DB      0
SVTCR:  DB      0
SVIL:   DB      0
SVI:    DB      0
LBABASE:   DS      4
CURLBA: DS      4
SECNO:  DB      0
PASSNO: DB      0
REFPTR: DW      0
INTCNT: DW      0
SECBAD: DB      0
FGOT0:  DB      0
FEXP0:  DB      0

STATS:                                  ; cleared for each mode
NREAD:  DS      4                       ; sector reads
NERR:   DS      4                       ; reads that failed (status)
NBADS:  DS      4                       ; sectors with wrong bytes
NBADB:  DS      4                       ; wrong bytes
NINT:   DW      0                       ; PRT0 interrupts
FIRST:  DB      0                       ; first bad byte recorded
FLBA:   DS      4
FOFF:   DW      0
FEXP:   DB      0
FGOT:   DB      0
FPASS:  DB      0
STATSZ  equ     $ - STATS

        align   32
VECTAB: DW      BADINT                  ; INT1
        DW      BADINT                  ; INT2
        DW      PRTINT                  ; PRT channel 0
        DW      BADINT                  ; PRT channel 1
        DW      BADINT                  ; DMA channel 0
        DW      BADINT                  ; DMA channel 1
        DW      BADINT                  ; CSI/O
        DW      BADINT                  ; ASCI 0
        DW      BADINT                  ; ASCI 1

BLKDAT: DS      512
        DS      128
STACK:
        if      $ > REF
        error   "program overlaps the reference copy at REF"
        endif

        end
