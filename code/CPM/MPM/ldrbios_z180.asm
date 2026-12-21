;**************************************************************
;*
;*  MP/M II loader BIOS (LDRBIOS) for the Kobalt182 (Z80182) board
;*
;*  Overlaid on DRI's MPMLDR.COM at 1700H.  MPMLDR runs under the
;*  CP/M 2.2 of this board and reads MPM.SYS from the CF card; this
;*  BIOS only needs console output and disk reads.
;*
;*  On the first SELDSK it
;*    - makes the CP/M BIOS write back a deferred (dirty) CF block,
;*      by reading two different blocks through it: MPM.SYS will soon
;*      overwrite that BIOS and its buffer;
;*    - reads the MBR to find the partitions.
;*
;*  The disk format is that of the CP/M BIOS (see bnkxios_z180.asm).
;*
;**************************************************************

        cpu     z180
        page    0

        include "../../common/definitions.asm"

NDISKS  equ     4

        org     1700H

        JP      BOOT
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

BOOT:
WBOOT:
LIST:
PUNCH:  RET

CONST:
LISTST: XOR     A
        RET

READER: LD      A, 1AH
        RET

CONIN:  IN0     A, (ESCC_A_CTRL)
        AND     RxRDY_MASK
        JR      Z, CONIN
        IN0     A, (ESCC_A_DATA)
        AND     7FH
        RET

CONOUT: IN0     A, (ESCC_A_CTRL)
        AND     TxRDY_MASK
        JR      Z, CONOUT
        LD      A, C
        OUT0    (ESCC_A_DATA), A
        RET

HOME:   LD      BC, 0
SETTRK: LD      (SEKTRK), BC
        RET

SETSEC: LD      (SEKSEC), BC
        RET

SETDMA: LD      (DMAADR), BC
        RET

SECTRAN:
        LD      H, B
        LD      L, C
        RET

WRITE:  LD      A, 1                    ; the loader never writes
        RET

SELDSK: LD      A, (INITOK)
        OR      A
        JR      NZ, SELDSK1
        PUSH    BC
        CALL    LDRINIT
        POP     BC
SELDSK1:
        LD      HL, 0
        LD      A, C
        CP      NDISKS
        RET     NC
        LD      (SEKDSK), A
        CALL    PARTPTR
        LD      A, (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        INC     HL
        OR      (HL)
        LD      HL, 0
        RET     Z
        LD      HL, DPH                 ; one DPH: only one drive is used
        RET

READ:   CALL    PARTPTR
        LD      DE, (SEKTRK)            ; LBA = partition start + track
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

        LD      A, (BUFVAL)             ; block already in BLKDAT?
        OR      A
        JR      Z, READ_CF
        LD      HL, LBA
        LD      DE, BUFLBA
        LD      B, 4
READ_CMP:
        LD      A, (DE)
        CP      (HL)
        JR      NZ, READ_CF
        INC     HL
        INC     DE
        DJNZ    READ_CMP
        JR      READ_COPY
READ_CF:
        XOR     A
        LD      (BUFVAL), A
        LD      HL, LBA
        CALL    CFRDBLK
        OR      A
        JR      NZ, READ_ERR
        LD      HL, LBA
        LD      DE, BUFLBA
        LD      BC, 4
        LDIR
        LD      A, 1
        LD      (BUFVAL), A
READ_COPY:
        LD      A, (SEKSEC)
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
        LD      DE, (DMAADR)
        LD      BC, 128
        LDIR
        XOR     A
        RET
READ_ERR:
        LD      A, 1
        RET

PARTPTR:
        LD      A, (SEKDSK)
        ADD     A, A
        ADD     A, A
        LD      E, A
        LD      D, 0
        LD      HL, PARTADDR
        ADD     HL, DE
        RET

;--------------------------------------------------------------
LDRINIT:
        LD      A, 1
        LD      (INITOK), A
        XOR     A
        LD      (BUFVAL), A

        ; flush the CP/M BIOS deferred write: two reads of different
        ; blocks through it (the second one at the latest evicts a dirty
        ; buffer).  Only if a CP/M BIOS is there (JP at 0000H).
        LD      A, (0000H)
        CP      0C3H
        JR      NZ, LDRINIT_MBR
        LD      C, 0
        LD      E, 18H                  ; SELDSK (offsets from WBOOT entry)
        CALL    CPMBIOS
        LD      BC, SCRATCH
        LD      E, 21H                  ; SETDMA
        CALL    CPMBIOS
        LD      BC, 0
        LD      E, 1EH                  ; SETSEC
        CALL    CPMBIOS
        LD      BC, 0
        LD      E, 1BH                  ; SETTRK
        CALL    CPMBIOS
        LD      E, 24H                  ; READ
        CALL    CPMBIOS
        LD      BC, 1
        LD      E, 1BH                  ; SETTRK
        CALL    CPMBIOS
        LD      E, 24H                  ; READ
        CALL    CPMBIOS

LDRINIT_MBR:
        LD      HL, PARTADDR
        LD      DE, PARTADDR + 1
        LD      BC, 15
        LD      (HL), 0
        LDIR
        LD      HL, ZEROLBA
        CALL    CFRDBLK
        OR      A
        JR      NZ, LDRINIT_BAD
        LD      HL, (BLKDAT + 510)
        LD      DE, 0AA55H
        OR      A
        SBC     HL, DE
        JR      NZ, LDRINIT_BAD
        LD      HL, BLKDAT + 446 + 8
        LD      DE, PARTADDR
        LD      B, 4
LDRINIT1:
        PUSH    BC
        LD      BC, 4
        LDIR
        LD      BC, 12
        ADD     HL, BC
        POP     BC
        DJNZ    LDRINIT1
        RET
LDRINIT_BAD:
        LD      HL, MSG_NOMBR
LDRINIT_MSG:
        LD      A, (HL)
        OR      A
        RET     Z
        LD      C, A
        CALL    CONOUT
        INC     HL
        JR      LDRINIT_MSG

; call the CP/M BIOS entry at WBOOT + E with BC
CPMBIOS:
        LD      HL, (0001H)
        LD      D, 0
        ADD     HL, DE
        JP      (HL)

        include "cf_mpm.asm"

MSG_NOMBR:
        DB      CR, LF, "LDRBIOS: no partition table on the CF card", CR, LF, 0

ZEROLBA:        DB      0, 0, 0, 0
INITOK:         DB      0
BUFVAL:         DB      0

DPH:    DW      0, 0, 0, 0, DIRBUF, DPBLK, 0, ALV

DPBLK:  DW      4                       ; SPT
        DB      4                       ; BSH
        DB      15                      ; BLM
        DB      0                       ; EXM
        DW      4063                    ; DSM
        DW      511                     ; DRM
        DB      0FFH                    ; AL0
        DB      00H                     ; AL1
        DW      0                       ; CKS: none (LDRBDOS has no 8000H flag)
        DW      17                      ; OFF

LDRBIOS_END:                            ; uninitialised data below: not in the file
SEKDSK:         DS      1
SEKTRK:         DS      2
SEKSEC:         DS      2
DMAADR:         DS      2
LBA:            DS      4
BUFLBA:         DS      4
PARTADDR:       DS      16
DIRBUF:         DS      128
SCRATCH:        DS      128
ALV:            DS      (4063 / 8) + 2
BLKDAT:         DS      512
LDRBIOS_TOP:

        if      LDRBIOS_TOP > 4000H
        error   "LDRBIOS too big"
        endif

        end
