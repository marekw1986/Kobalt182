;**************************************************************
;*
;*  CF card (ATA PIO, LBA, 8-bit data port) block driver
;*  shared by the MP/M II XIOS and LDRBIOS.
;*
;*  The including file must define BLKDAT (512-byte buffer).
;*
;*  CFRDBLK  - HL -> 4-byte LBA (little endian); reads 512 bytes
;*             into BLKDAT.            Returns A=0 ok, A=1 error.
;*  CFWRBLK  - HL -> 4-byte LBA; writes BLKDAT to the card.
;*             Returns A=0 ok, A=1 error.
;*  Both destroy A, B, DE, HL.
;*
;**************************************************************

; wait until the card is not busy
CFWAIT:
        IN0     A, (CFREG7)
        AND     80H
        JR      NZ, CFWAIT
        RET

; HL -> LBA: program LBA registers and a sector count of one
CFSETLBA:
        CALL    CFWAIT
        LD      A, (HL)
        OUT0    (CFREG3), A             ; LBA 7..0
        INC     HL
        LD      A, (HL)
        OUT0    (CFREG4), A             ; LBA 15..8
        INC     HL
        LD      A, (HL)
        OUT0    (CFREG5), A             ; LBA 23..16
        INC     HL
        LD      A, (HL)
        AND     0FH                     ; LBA 27..24
        OR      0E0H                    ; LBA mode, master
        OUT0    (CFREG6), A
        LD      A, 01H
        OUT0    (CFREG2), A             ; one sector
        RET

; issue command A, then wait for the card to finish/ask for data.
; Returns Z when the card asks for data (DRQ) without error, NZ otherwise
CFCMD:
        PUSH    AF
        CALL    CFWAIT
        POP     AF
        OUT0    (CFREG7), A
        EX      (SP), HL                ; > 400 ns before reading status
        EX      (SP), HL
        CALL    CFWAIT
        IN0     A, (CFREG7)
        AND     09H                     ; ERR | DRQ
        CP      08H                     ; DRQ and no error?
        RET

CFRDBLK:
        CALL    CFSETLBA
        LD      A, 20H                  ; READ SECTOR(S)
        CALL    CFCMD
        JR      NZ, CFERR
        LD      DE, BLKDAT
        LD      B, 0
CFRD1:  IN0     A, (CFREG0)
        LD      (DE), A
        INC     DE
        DJNZ    CFRD1
CFRD2:  IN0     A, (CFREG0)
        LD      (DE), A
        INC     DE
        DJNZ    CFRD2
        JR      CFDONE

CFWRBLK:
        CALL    CFSETLBA
        LD      A, 30H                  ; WRITE SECTOR(S)
        CALL    CFCMD
        JR      NZ, CFERR
        LD      DE, BLKDAT
        LD      B, 0
CFWR1:  LD      A, (DE)
        OUT0    (CFREG0), A
        INC     DE
        DJNZ    CFWR1
CFWR2:  LD      A, (DE)
        OUT0    (CFREG0), A
        INC     DE
        DJNZ    CFWR2
CFDONE: EX      (SP), HL
        EX      (SP), HL
        CALL    CFWAIT
        IN0     A, (CFREG7)
        AND     01H                     ; ERR bit -> A = 0 ok / 1 error
        RET
CFERR:  LD      A, 01H
        RET
