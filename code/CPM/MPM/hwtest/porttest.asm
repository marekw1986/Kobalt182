;**************************************************************
;*
;*  PORTTEST - read unchanging registers over and over
;*  (Kobalt182; an ordinary program: sets up nothing, so it also
;*  runs under MP/M II while the system ticks interrupt it)
;*
;*  PORTTEST [s]     s = seconds per register (default 60)
;*
;*  For each register: read it once, then read it again for about s
;*  seconds (32 reads per loop, IN/CP/CALL NZ unrolled) and count the
;*  reads that differ from the first one:
;*    CF status register (A7H)   50H when the card is idle
;*    ESCC B RR12                BRG time constant (pointer write + read)
;*    Z180 CBAR (3AH)            internal register (no external cycle)
;*    RAM byte                   control
;*  Nothing else should use the CF card or ESCC channel B meanwhile
;*  (with NCONS = 2 the XIOS polls channel B and the ESCC count means
;*  nothing).  The timing assumes CPU_HZ (-D CPU_HZ=...).
;*
;**************************************************************

        cpu     z180
        page    0

        include "../../../common/definitions.asm"

        ifndef  CPU_HZ
CPU_HZ  equ     12500000
        endif

; Z180 T-states of one loop of 32 checks: IN0 A,(n) 12 + CP B 4 + CALL NZ
; (not taken) 6 = 22 each (ESCC: + OUT0 13), plus about 30 for the loop.
; On the Kobalt182 (12.5 MHz, WSG = 88H) the loops measured about 2.2 times
; slower than this, probably memory wait states: 60 s takes about 130 s.
LOOPS_IO        equ     CPU_HZ / (32 * 22 + 30)
LOOPS_ESCC      equ     CPU_HZ / (32 * 35 + 30)
LOOPS_RAM       equ     CPU_HZ / (32 * 16 + 30)  ; LD A,(HL) 6

        org     0100H

START:  LD      SP, STACK
        CALL    PRINT
        DB      "PORTTEST - repeated reads of unchanging registers", CR, LF, 0
        CALL    ISMPM
        JR      NZ, CPM
        CALL    PRINT
        DB      "Running under MP/M: the system ticks interrupt the reads.", CR, LF, 0
        JR      ARGS
CPM:    CALL    PRINT
        DB      "Running under CP/M: no interrupts.", CR, LF, 0
ARGS:   CALL    GETARGS
        LD      A, H
        OR      L
        JR      NZ, SETSEC
        LD      HL, 60
SETSEC: LD      (SECS), HL

        ; CF status register
        CALL    PRINT
        DB      "CF status (A7H)   ", 0
        LD      HL, LOOPS_IO
        CALL    SETCNT
        CALL    CLRBAD
        IN0     A, (CFREG7)
        LD      B, A
        LD      (REFV), A
TCF:
        rept    32
        IN0     A, (CFREG7)
        CP      B
        CALL    NZ, BAD
        endm
        CALL    DECCNT
        JP      NZ, TCF
        CALL    RESULT

        ; ESCC channel B, RR12
        CALL    PRINT
        DB      "ESCC B RR12       ", 0
        LD      HL, LOOPS_ESCC
        CALL    SETCNT
        CALL    CLRBAD
        LD      C, 12
        OUT0    (ESCC_B_CTRL), C
        IN0     A, (ESCC_B_CTRL)
        LD      B, A
        LD      (REFV), A
TESCC:
        rept    32
        OUT0    (ESCC_B_CTRL), C
        IN0     A, (ESCC_B_CTRL)
        CP      B
        CALL    NZ, BAD
        endm
        CALL    DECCNT
        JP      NZ, TESCC
        CALL    RESULT

        ; Z180 internal register CBAR
        CALL    PRINT
        DB      "Z180 CBAR (3AH)   ", 0
        LD      HL, LOOPS_IO
        CALL    SETCNT
        CALL    CLRBAD
        IN0     A, (CBAR)
        LD      B, A
        LD      (REFV), A
TCBAR:
        rept    32
        IN0     A, (CBAR)
        CP      B
        CALL    NZ, BAD
        endm
        CALL    DECCNT
        JP      NZ, TCBAR
        CALL    RESULT

        ; RAM byte (control)
        CALL    PRINT
        DB      "RAM byte          ", 0
        LD      HL, LOOPS_RAM
        CALL    SETCNT
        CALL    CLRBAD
        LD      HL, RAMBYTE
        LD      A, (HL)
        LD      B, A
        LD      (REFV), A
TRAM:
        rept    32
        LD      A, (HL)
        CP      B
        CALL    NZ, BAD
        endm
        PUSH    HL
        CALL    DECCNT
        POP     HL
        JP      NZ, TRAM
        CALL    RESULT

        CALL    PRINT
        DB      "Done.", CR, LF, 0
        JP      0

; HL = loops per second: COUNT = HL * SECS (24 bits), NREAD = 0
SETCNT: LD      DE, (SECS)
        XOR     A
        LD      (COUNT), A
        LD      (COUNT + 1), A
        LD      (COUNT + 2), A
SC1:    LD      A, D
        OR      E
        JR      Z, SC2
        DEC     DE
        LD      A, (COUNT)
        ADD     A, L
        LD      (COUNT), A
        LD      A, (COUNT + 1)
        ADC     A, H
        LD      (COUNT + 1), A
        LD      A, (COUNT + 2)
        ADC     A, 0
        LD      (COUNT + 2), A
        JR      SC1
SC2:    LD      HL, 0
        LD      (NREAD), HL
        LD      (NREAD + 2), HL
        RET

; one loop done: NREAD += 32, COUNT -= 1.  NZ while loops remain.
; Keeps B and C.
DECCNT: LD      HL, NREAD
        LD      A, (HL)
        ADD     A, 32
        LD      (HL), A
        JR      NC, DC1
        CALL    INC32C
DC1:    LD      HL, (COUNT)
        LD      A, H
        OR      L
        JR      NZ, DC2
        LD      A, (COUNT + 2)
        DEC     A
        LD      (COUNT + 2), A
DC2:    DEC     HL
        LD      (COUNT), HL
        LD      A, H
        OR      L
        RET     NZ
        LD      A, (COUNT + 2)
        OR      A
        RET

; carry into NREAD + 1..3
INC32C: INC     HL
        INC     (HL)
        RET     NZ
        INC     HL
        INC     (HL)
        RET     NZ
        INC     HL
        INC     (HL)
        RET

CLRBAD: LD      HL, 0
        LD      (NBAD), HL
        LD      (NBAD + 2), HL
        XOR     A
        LD      (FIRST), A
        RET

; a read differed: A = value read.  Keeps all registers.
BAD:    PUSH    HL
        PUSH    AF
        LD      HL, NBAD
        CALL    INC32
        LD      A, (FIRST)
        OR      A
        JR      NZ, BAD1
        INC     A
        LD      (FIRST), A
        POP     AF
        LD      (FIRSTV), A
        POP     HL
        RET
BAD1:   POP     AF
        POP     HL
        RET

RESULT: CALL    PRINT
        DB      "value ", 0
        LD      A, (REFV)
        CALL    PRHEX2
        CALL    PRINT
        DB      "H, reads ", 0
        LD      HL, NREAD
        CALL    PRDEC32
        CALL    PRINT
        DB      ", different ", 0
        LD      HL, NBAD
        CALL    PRDEC32
        LD      A, (FIRST)
        OR      A
        JR      Z, RES1
        CALL    PRINT
        DB      " (first: ", 0
        LD      A, (FIRSTV)
        CALL    PRHEX2
        CALL    PRINT
        DB      "H)", 0
RES1:   JP      CRLF

        include "util.asm"

SECS:   DW      60
COUNT:  DS      3
NREAD:  DS      4
NBAD:   DS      4
FIRST:  DB      0
FIRSTV: DB      0
REFV:   DB      0
RAMBYTE:
        DB      0A5H
        DS      128
STACK:
        end
