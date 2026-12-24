;**************************************************************
;*
;*  Console output and number helpers for the hardware tests
;*  (CP/M 2.2 / MP/M II BDOS calls only).
;*
;**************************************************************

BDOS    equ     0005H
TAIL    equ     0080H                   ; command tail: length, text

; A -> console.  Keeps BC, DE, HL.
PUTC:   PUSH    HL
        PUSH    DE
        PUSH    BC
        LD      E, A
        LD      C, 2
        CALL    BDOS
        POP     BC
        POP     DE
        POP     HL
        RET

; HL -> zero-terminated string.  Keeps BC, DE.
PUTS:   LD      A, (HL)
        OR      A
        RET     Z
        CALL    PUTC
        INC     HL
        JR      PUTS

; the string that follows the CALL, zero-terminated.  Keeps BC, DE.
PRINT:  EX      (SP), HL
        CALL    PUTS
        INC     HL
        EX      (SP), HL
        RET

CRLF:   LD      A, CR
        CALL    PUTC
        LD      A, LF
        JP      PUTC

; A as two hex digits.  Keeps BC, DE, HL.
PRHEX2: PUSH    AF
        RRCA
        RRCA
        RRCA
        RRCA
        CALL    PRNIB
        POP     AF
PRNIB:  AND     0FH
        ADD     A, 90H
        DAA
        ADC     A, 40H
        DAA
        JP      PUTC

; HL as four hex digits.  Keeps BC, DE, HL.
PRHEX4: LD      A, H
        CALL    PRHEX2
        LD      A, L
        JP      PRHEX2

; HL -> 32-bit little-endian value, printed in decimal.  Keeps BC, DE.
PRDEC32:
        PUSH    BC
        PUSH    DE
        LD      DE, NUMTMP              ; work on a copy
        LD      BC, 4
        LDIR
        LD      B, 0                    ; digits pushed
PRD1:   LD      HL, NUMTMP + 3          ; NUMTMP /= 10, remainder in A
        LD      C, 4
        XOR     A
PRD2:   PUSH    BC
        LD      B, A                    ; remainder (0..9) * 256 + byte
        LD      C, (HL)
        LD      A, 0                    ; quotient
PRD3:   PUSH    AF                      ; BC -= 10 while BC >= 10
        LD      A, B
        OR      A
        JR      NZ, PRD4
        LD      A, C
        CP      10
        JR      C, PRD5
PRD4:   LD      A, C
        SUB     10
        LD      C, A
        LD      A, B
        SBC     A, 0
        LD      B, A
        POP     AF
        INC     A
        JR      PRD3
PRD5:   POP     AF
        LD      (HL), A                 ; quotient byte
        LD      A, C                    ; remainder
        POP     BC
        DEC     HL
        DEC     C
        JR      NZ, PRD2
        PUSH    AF                      ; save the digit
        INC     B
        LD      HL, (NUMTMP)
        LD      A, H
        OR      L
        LD      HL, (NUMTMP + 2)
        OR      H
        OR      L
        JR      NZ, PRD1
PRD6:   POP     AF
        ADD     A, '0'
        CALL    PUTC
        DJNZ    PRD6
        POP     DE
        POP     BC
        RET

; HL -> 16-bit value, printed in decimal
PRDEC16:
        LD      E, (HL)
        INC     HL
        LD      D, (HL)
        LD      (NUMW), DE
        LD      HL, 0
        LD      (NUMW + 2), HL
        LD      HL, NUMW
        JP      PRDEC32

; HL -> 32-bit counter: add one.  Keeps everything but the flags.
INC32:  PUSH    HL
        INC     (HL)
        JR      NZ, INC32X
        INC     HL
        INC     (HL)
        JR      NZ, INC32X
        INC     HL
        INC     (HL)
        JR      NZ, INC32X
        INC     HL
        INC     (HL)
INC32X: POP     HL
        RET

; first decimal number in the command tail -> HL (0 if none);
; also returns the first letter of the tail in E (0 if none)
GETARGS:
        LD      HL, TAIL
        LD      B, (HL)
        INC     HL
        LD      DE, 0
        LD      (ARGNUM), DE
        INC     B
GA1:    DEC     B
        JR      Z, GA4
        LD      A, (HL)
        INC     HL
        CP      'A'
        JR      C, GA2
        LD      C, A
        LD      A, E
        OR      A
        JR      NZ, GA1
        LD      E, C                    ; first letter
        JR      GA1
GA2:    SUB     '0'
        CP      10
        JR      NC, GA1
        PUSH    HL                      ; ARGNUM = ARGNUM * 10 + digit
        PUSH    DE
        LD      HL, (ARGNUM)
        LD      D, H
        LD      E, L
        ADD     HL, HL
        ADD     HL, HL
        ADD     HL, DE
        ADD     HL, HL
        LD      E, A
        LD      D, 0
        ADD     HL, DE
        LD      (ARGNUM), HL
        POP     DE
        POP     HL
        JR      GA1
GA4:    LD      HL, (ARGNUM)
        RET

; Z if running under MP/M (BDOS 12 returns H = 1)
ISMPM:  LD      C, 12
        CALL    BDOS
        LD      A, H
        CP      1
        RET

NUMTMP: DS      4
NUMW:   DS      4
ARGNUM: DW      0
