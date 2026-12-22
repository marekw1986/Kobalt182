; Kobalt182 hardware diagnostic.
;
; Put on the boot tracks of CF partition 1 in place of CP/M: the ROM
; bootloader loads 17 sectors to DC00H and jumps to F200H, as for CP/M.
; Read-only for the CF card; it never writes to it.
;
; Tests, each pass, in this order:
;   1. Self CRC of the loaded image (ROM loader + CF + RAM at DC00H..)
;   2. ROM shadowing: does RAM replace the ROM at 0000H after SCR=68H?
;   3. Address lines A0-A15: writes 0AAH to 0 and each 2^n, checks that
;      no other of these addresses changed (that would be an alias)
;   4. Data bus D0-D7 at 00100H and 09000H
;   5. CF: 16 MBR reads, the 17 boot sectors compared with what the ROM
;      loaded, 64 sectors read twice and compared. Every read counts the
;      bytes the card delivers, so short or long transfers show up.
;   6. A16-A18: data bus at 40100H, then the line test over A0-A18. Last,
;      because a shorted high line can hang or reset the board.
;   7. Full 512K RAM test, two patterns (skips 0D000H-0FFFFH, which holds
;      this program); skipped when 3 or 6 failed, unless forced with F
;
; Memory map used: common area 0 = 0000H-0FFFH and common area 1 =
; 2000H-FFFFH, both 1:1 onto physical memory; the bank area 1000H-1FFFH
; is a 4K window moved with BBR onto any physical page.

		CPU	Z180

		include "../../common/definitions.asm"

STACK_TOP	EQU	0FFD0H
BUF		EQU	0C000H		; CF sector buffer (512)
CRCTAB		EQU	0C200H		; 2 x 64 sector CRCs
NSTRESS		EQU	64		; sectors in the read-twice test
NLT		EQU	20		; address-line test addresses
MAXMSG		EQU	16		; detail lines printed per test

		ORG	0DC00H
DIAG_BASE:
START:
		DI
		LD	SP, STACK_TOP
		XOR	A
		LD	(PASSNO), A
		LD	(PASSNO+1), A
		LD	(FORCE), A
		LD	(LOOPING), A
		CALL	PR
		DB	CR, CR, '*** Kobalt182 hardware diagnostic ***', CR, 0

		; 1. Self CRC, before anything in the image is written
		LD	HL, 0
		LD	DE, DIAG_BASE
		LD	BC, IMG_CRC-DIAG_BASE
		CALL	CRCBUF
		LD	(SELFCRC), HL
		CALL	PR
		DB	'Image CRC 0x', 0
		CALL	PHEX16
		LD	DE, (IMG_CRC)
		OR	A
		SBC	HL, DE
		JR	Z, SELF_OK
		CALL	PR
		DB	' BAD, expected 0x', 0
		EX	DE, HL
		CALL	PHEX16
		CALL	PR
		DB	' (load from CF to RAM at DC00H-F204H is unreliable)', CR, 0
		JR	SELF_DONE
SELF_OK:
		CALL	PR
		DB	' OK', CR, 0
SELF_DONE:
		; The ROM is still mapped at 0000H: keep its first bytes
		LD	HL, 0
		LD	DE, ROMSAV
		LD	BC, 16
		LDIR

		; Memory map for the tests (see the header)
		LD	A, 21H
		OUT0	(CBAR), A
		XOR	A
		OUT0	(CBR), A
		OUT0	(BBR), A
		; ROM off, RAM chip select over the whole 512K
		LD	A, 68H
		OUT0	(SCR), A
		XOR	A
		OUT0	(RAMLBR), A
		LD	A, 7FH
		OUT0	(RAMUBR), A

;----------------------------------------------------------------------
MAIN_LOOP:
		LD	HL, (PASSNO)
		INC	HL
		LD	(PASSNO), HL
		XOR	A
		LD	(FAILS), A
		CALL	PR
		DB	CR, '--- Pass 0x', 0
		CALL	PHEX16
		CALL	PR
		DB	' ---', CR, 0
		CALL	T_ROM
		CALL	T_LINES64
		LD	A, (LFAIL)
		LD	(LFAIL64), A
		CALL	T_DATA
		CALL	T_CF
		CALL	T_HIGH
		LD	A, (LFAIL64)
		LD	B, A
		LD	A, (LFAIL)
		OR	B
		LD	B, A
		LD	A, (FORCE)
		CPL
		AND	B
		JR	Z, MAIN_FULL
		CALL	PR
		DB	'Full RAM test skipped: address lines failed (press F to force it)', CR, 0
		JR	MAIN_CF
MAIN_FULL:
		CALL	T_FULL
MAIN_CF:
		LD	A, (FAILS)
		OR	A
		JR	NZ, MAIN_BAD
		CALL	PR
		DB	'Pass result: all tests OK', CR, 0
		JR	MAIN_MENU
MAIN_BAD:
		CALL	PR
		DB	'Pass result: FAILED (failing tests: 0x', 0
		CALL	HEXDUMP_A
		CALL	PR
		DB	'; 1=ROM 2=data 4=lines 8=RAM 10=CF)', CR, 0
MAIN_MENU:
		LD	A, (LOOPING)
		OR	A
		JR	Z, MENU_ASK
		CALL	KBHIT
		JP	Z, MAIN_LOOP		; loop until a key arrives
		CALL	GETKEY
		XOR	A
		LD	(LOOPING), A
MENU_ASK:
		CALL	PR
		DB	'R = run again, F = run with forced full RAM test (with bad address', CR
		DB	'lines it can overwrite this program and hang),', CR
		DB	'L = loop until a key is pressed', CR, '> ', 0
MENU_KEY:
		CALL	GETKEY
		AND	5FH			; upper case
		LD	(TMPV), A
		CP	'R'
		JR	Z, MENU_R
		CP	'F'
		JR	Z, MENU_F
		CP	'L'
		JR	NZ, MENU_KEY
		LD	A, 1
		LD	(LOOPING), A
		JR	MENU_GO
MENU_F:
		LD	A, 0FFH
		LD	(FORCE), A
		JR	MENU_GO
MENU_R:
		XOR	A
		LD	(FORCE), A
MENU_GO:
		LD	A, (TMPV)
		CALL	OUT_CHAR
		CALL	NEWLINE
		JP	MAIN_LOOP

;----------------------------------------------------------------------
; 2. ROM shadowing. ROMSAV = what 0000H-000FH read while the ROM was on.
T_ROM:
		CALL	PR
		DB	'ROM shadow: ROM bytes at 0000H were ', 0
		LD	DE, ROMSAV
		LD	B, 4
		CALL	HEXDUMP
		LD	HL, 0
		LD	DE, ROMSAV
		LD	BC, 0			; B = still ROM, C = wrong
TR_LOOP:
		LD	A, (DE)
		CPL
		LD	(HL), A
		LD	A, (DE)
		CPL
		CP	(HL)
		JR	Z, TR_NEXT
		LD	A, (DE)
		CP	(HL)
		JR	NZ, TR_WRONG
		INC	B
		JR	TR_NEXT
TR_WRONG:
		INC	C
TR_NEXT:
		INC	HL
		INC	DE
		LD	A, L
		CP	16
		JR	NZ, TR_LOOP
		LD	A, B
		OR	C
		JR	NZ, TR_BAD
		CALL	PR
		DB	'- RAM there now: OK', CR, 0
		RET
TR_BAD:
		CALL	PR
		DB	CR, '  FAIL: of 16 bytes at 0000H, 0x', 0
		LD	A, B
		CALL	HEXDUMP_A
		CALL	PR
		DB	' still read as ROM, 0x', 0
		LD	A, C
		CALL	HEXDUMP_A
		CALL	PR
		DB	' read back wrong', CR, 0
		LD	A, 01H
		JP	ADDFAIL

;----------------------------------------------------------------------
; 3. Data bus. A pattern is written, its complement written to the next
; byte (so a floating bus cannot hand the pattern back), then read.
T_DATA:
		CALL	PR
		DB	'Data bus D0-D7 at 00100H, 09000H: ', 0
		XOR	A
		LD	(DBAD), A
		CALL	PR
		DB	CR, '  00100H ', 0
		LD	C, 00H
		LD	HL, 0100H
		CALL	TD_AT
		CALL	PR
		DB	CR, '  09000H ', 0
		LD	C, 00H
		LD	HL, 9000H
		CALL	TD_AT
		CALL	PR
		DB	CR, '  ', 0
TD_RESULT:
		LD	A, (DBAD)
		OR	A
		JR	NZ, TD_BAD
		CALL	PR
		DB	'OK', CR, 0
		RET
TD_BAD:
		CALL	PR
		DB	'FAIL, bad bits mask 0x', 0
		CALL	HEXDUMP_A
		CALL	PRBITS8
		CALL	NEWLINE
		LD	A, 02H
		JP	ADDFAIL

; A16-A18. A short on one of them can make the board hang or reset here.
T_HIGH:
		CALL	PR
		DB	'High address lines A16-A18 (a hang or reset here points at them):', CR
		DB	'  Data bus at 40100H (A18=1): ', 0
		XOR	A
		LD	(DBAD), A
		LD	C, 04H
		LD	HL, 0100H
		CALL	TD_AT
		CALL	PR
		DB	' ', 0
		CALL	TD_RESULT
		JP	T_LINES512

; C:HL = physical address
TD_AT:
		CALL	MAPPHYS
		LD	DE, PATTAB
TD_LOOP:
		LD	A, (DE)
		LD	(HL), A
		INC	HL
		CPL
		LD	(HL), A
		DEC	HL
		LD	A, (DE)
		XOR	(HL)
		LD	B, A
		LD	A, (DBAD)
		OR	B
		LD	(DBAD), A
		LD	A, '.'
		CALL	OUT_CHAR
		INC	DE
		LD	A, E
		CP	PATTAB_END&0FFH
		JR	NZ, TD_LOOP
		RET

PATTAB:		DB	01H, 02H, 04H, 08H, 10H, 20H, 40H, 80H
		DB	0FEH, 0FDH, 0FBH, 0F7H, 0EFH, 0DFH, 0BFH, 07FH
		DB	00H, 0FFH, 55H, 0AAH
PATTAB_END:

;----------------------------------------------------------------------
; 4. Address lines. All NLT addresses get 55H; then each in turn gets
; 0AAH and every other one must still read 55H.
T_LINES64:
		LD	A, 17
		LD	(NLTV), A
		CALL	PR
		DB	'Address lines A0-A15 (64K, A18 kept low): ', 0
		JR	T_LINES
T_LINES512:
		LD	A, NLT
		LD	(NLTV), A
		CALL	PR
		DB	'  Address lines A0-A18 (512K): ', 0
T_LINES:
		XOR	A
		LD	(LFAIL), A
		LD	(NMSG), A
		LD	(SUSP), A
		LD	(SUSP+1), A
		LD	(SUSP+2), A
		CALL	TL_FILL
		XOR	A
TL_I:
		LD	(IDX), A
		PUSH	AF
		CALL	PR
		DB	' ', 0
		CALL	PRDEC
		POP	AF
		CALL	LT_MAP
		LD	(HL), 0AAH
		XOR	A
TL_J:
		LD	(JDX), A
		LD	B, A
		LD	A, (IDX)
		CP	B
		JR	Z, TL_JNEXT
		LD	A, B
		CALL	LT_MAP
		LD	A, (HL)
		CP	55H
		CALL	NZ, TL_ALIAS
TL_JNEXT:
		LD	A, (JDX)
		INC	A
		LD	HL, NLTV
		CP	(HL)
		JR	NZ, TL_J
		LD	A, (IDX)
		CALL	LT_MAP
		LD	A, (HL)
		CP	0AAH
		CALL	NZ, TL_NOHOLD
		CALL	TL_FILL
		LD	A, (IDX)
		INC	A
		LD	HL, NLTV
		CP	(HL)
		JR	NZ, TL_I

		LD	A, (LFAIL)
		OR	A
		JR	NZ, TL_BAD
		CALL	PR
		DB	CR, '  OK', CR, 0
		RET
TL_BAD:
		CALL	PR
		DB	CR, '  FAIL. Suspect address lines:', 0
		LD	HL, SUSP
		LD	C, 0			; line number
		LD	B, 3
TL_SB:
		LD	A, (HL)
		LD	E, 8
TL_SBIT:
		RRCA
		JR	NC, TL_SNEXT
		PUSH	AF
		CALL	PR
		DB	' A', 0
		PUSH	BC
		LD	A, C
		CALL	PRDEC
		POP	BC
		POP	AF
TL_SNEXT:
		INC	C
		DEC	E
		JR	NZ, TL_SBIT
		INC	HL
		DJNZ	TL_SB
		CALL	PR
		DB	CR, '  (stuck line: all aliases differ in that bit; shorted'
		DB	' lines: in two bits)', CR, 0
		LD	A, 04H
		JP	ADDFAIL

TL_FILL:
		XOR	A
TL_F1:
		PUSH	AF
		CALL	LT_MAP
		LD	(HL), 55H
		POP	AF
		INC	A
		LD	HL, NLTV
		CP	(HL)
		JR	NZ, TL_F1
		RET

; Address JDX read A (not 55H) after the write to IDX
TL_ALIAS:
		LD	(TMPV), A
		LD	A, 1
		LD	(LFAIL), A
		; SUSP |= phys(IDX) ^ phys(JDX)
		LD	A, (IDX)
		CALL	LT_ADDR
		LD	(TMP3), HL
		LD	A, C
		LD	(TMP3+2), A
		LD	A, (JDX)
		CALL	LT_ADDR
		LD	A, (TMP3)
		XOR	L
		LD	B, A
		LD	A, (SUSP)
		OR	B
		LD	(SUSP), A
		LD	A, (TMP3+1)
		XOR	H
		LD	B, A
		LD	A, (SUSP+1)
		OR	B
		LD	(SUSP+1), A
		LD	A, (TMP3+2)
		XOR	C
		LD	B, A
		LD	A, (SUSP+2)
		OR	B
		LD	(SUSP+2), A
		CALL	MSGOK
		RET	Z
		CALL	PR
		DB	CR, '  write to ', 0
		LD	A, (IDX)
		CALL	LT_ADDR
		CALL	PRPHYS
		CALL	PR
		DB	' also changed ', 0
		LD	A, (JDX)
		CALL	LT_ADDR
		CALL	PRPHYS
		CALL	PR
		DB	' (read ', 0
		LD	A, (TMPV)
		CALL	HEXDUMP_A
		CALL	PR
		DB	')', 0
		RET

TL_NOHOLD:
		LD	(TMPV), A
		LD	A, 1
		LD	(LFAIL), A
		CALL	MSGOK
		RET	Z
		CALL	PR
		DB	CR, '  ', 0
		LD	A, (IDX)
		CALL	LT_ADDR
		CALL	PRPHYS
		CALL	PR
		DB	' did not keep 0AAH (read ', 0
		LD	A, (TMPV)
		CALL	HEXDUMP_A
		CALL	PR
		DB	')', 0
		RET

; A = index into LTAB -> C:HL = physical address
LT_ADDR:
		LD	L, A
		LD	H, 0
		LD	E, L
		LD	D, H
		ADD	HL, HL
		ADD	HL, DE
		LD	DE, LTAB
		ADD	HL, DE
		LD	E, (HL)
		INC	HL
		LD	D, (HL)
		INC	HL
		LD	C, (HL)
		EX	DE, HL
		RET

; A = index into LTAB -> HL = logical address (BBR set)
LT_MAP:
		CALL	LT_ADDR
		JP	MAPPHYS

; Physical addresses: low, middle, high byte
LTAB:		DB	00H, 00H, 00H
		DB	01H, 00H, 00H
		DB	02H, 00H, 00H
		DB	04H, 00H, 00H
		DB	08H, 00H, 00H
		DB	10H, 00H, 00H
		DB	20H, 00H, 00H
		DB	40H, 00H, 00H
		DB	80H, 00H, 00H
		DB	00H, 01H, 00H
		DB	00H, 02H, 00H
		DB	00H, 04H, 00H
		DB	00H, 08H, 00H
		DB	00H, 10H, 00H
		DB	00H, 20H, 00H
		DB	00H, 40H, 00H
		DB	00H, 80H, 00H
		DB	00H, 00H, 01H
		DB	00H, 00H, 02H
		DB	00H, 00H, 04H

;----------------------------------------------------------------------
; 5. Full RAM test: every byte of every 4K page but 0DH-0FH gets
; low ^ (high & 0FH) ^ page ^ mask, all pages are written before any is
; checked (so aliased pages show up), mask = 00H, then 0FFH.
T_FULL:
		CALL	PR
		DB	'Full RAM test 00000H-7FFFFH (skips 0D000H-0FFFFH): ', 0
		XOR	A
		LD	(NMSG), A
		LD	(DBAD), A
		LD	(RAMERR), A
		LD	(RAMERR+1), A
		LD	(PMASK), A
TF_PASS:
		; write all pages
		XOR	A
TF_WPG:
		LD	(PGNO), A
		CALL	TF_SKIP
		JR	Z, TF_WNEXT
		LD	A, (PGNO)
		CALL	MAPPAGE
		LD	A, (PGNO)
		LD	D, A
		LD	A, (PMASK)
		XOR	D
		LD	D, A			; D = page ^ mask
		LD	BC, 1000H
TF_W:
		LD	A, H
		AND	0FH
		XOR	L
		XOR	D
		LD	(HL), A
		INC	HL
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, TF_W
TF_WNEXT:
		LD	A, (PGNO)
		INC	A
		CP	80H
		JR	NZ, TF_WPG
		; check all pages
		XOR	A
TF_RPG:
		LD	(PGNO), A
		AND	0FH
		LD	A, '.'
		CALL	Z, OUT_CHAR
		CALL	TF_SKIP
		JR	Z, TF_RNEXT
		LD	A, (PGNO)
		CALL	MAPPAGE
		LD	A, (PGNO)
		LD	D, A
		LD	A, (PMASK)
		XOR	D
		LD	D, A
		LD	BC, 1000H
TF_R:
		LD	A, H
		AND	0FH
		XOR	L
		XOR	D
		CP	(HL)
		CALL	NZ, TF_ERR
		INC	HL
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, TF_R
TF_RNEXT:
		LD	A, (PGNO)
		INC	A
		CP	80H
		JR	NZ, TF_RPG
		LD	A, (PMASK)
		CPL
		LD	(PMASK), A
		OR	A
		JR	NZ, TF_PASS		; second pass with mask 0FFH

		LD	HL, (RAMERR)
		LD	A, H
		OR	L
		JR	NZ, TF_BAD
		CALL	PR
		DB	' OK', CR, 0
		RET
TF_BAD:
		CALL	PR
		DB	CR, '  FAIL: 0x', 0
		CALL	PHEX16
		CALL	PR
		DB	' bad bytes (FFFF = or more), bad data bits 0x', 0
		LD	A, (DBAD)
		CALL	HEXDUMP_A
		CALL	PRBITS8
		CALL	NEWLINE
		LD	A, 08H
		JP	ADDFAIL

; Z if PGNO is one of ours (0DH-0FH)
TF_SKIP:
		LD	A, (PGNO)
		CP	0DH
		JR	C, TF_SKNO
		CP	10H
		JR	NC, TF_SKNO
		XOR	A
		RET
TF_SKNO:
		OR	1
		RET

; A = expected, (HL) = what is there
TF_ERR:
		PUSH	AF
		PUSH	BC
		PUSH	DE
		LD	B, A
		XOR	(HL)
		LD	C, A
		LD	A, (DBAD)
		OR	C
		LD	(DBAD), A
		LD	DE, (RAMERR)
		INC	DE
		LD	A, D
		OR	E
		JR	Z, TF_ESAT
		LD	(RAMERR), DE
TF_ESAT:
		CALL	MSGOK
		JR	Z, TF_EEND
		CALL	PR
		DB	CR, '  at ', 0
		PUSH	HL
		; physical = PGNO:offset
		LD	A, (PGNO)
		RRCA
		RRCA
		RRCA
		RRCA
		LD	C, A
		AND	0F0H
		LD	E, A
		LD	A, H
		AND	0FH
		OR	E
		LD	H, A
		LD	A, C
		AND	0FH
		LD	C, A
		CALL	PRPHYS
		POP	HL
		CALL	PR
		DB	' wrote ', 0
		LD	A, B
		CALL	HEXDUMP_A
		CALL	PR
		DB	' read ', 0
		LD	A, (HL)
		CALL	HEXDUMP_A
TF_EEND:
		POP	DE
		POP	BC
		POP	AF
		RET

; A = 4K physical page -> HL = logical address of its first byte
MAPPAGE:
		LD	C, A
		LD	H, A
		LD	L, 0
		; C:HL = page << 12
		LD	A, C
		RRCA
		RRCA
		RRCA
		RRCA
		LD	C, A
		AND	0F0H
		LD	H, A
		LD	A, C
		AND	0FH
		LD	C, A
		JP	MAPPHYS

;----------------------------------------------------------------------
; 6. CF card
T_CF:
		XOR	A
		LD	(CFERRS), A
		LD	(NMSG), A
		LD	(EARLYMAX), A
		LD	(EARLYMAX+1), A
		CALL	PR
		DB	'CF status register: 0x', 0
		IN0	A, (CFREG7)
		CALL	HEXDUMP_A
		CALL	PR
		DB	' (50 = ready)', CR, 0

		; a) MBR, 16 times
		CALL	PR
		DB	'CF MBR read x16: ', 0
		XOR	A
		LD	(MISM), A
		LD	(CNT), A
		LD	HL, 0
		LD	(LBA0), HL
		LD	(LBA2), HL
TC_MBR:
		CALL	CF_READ
		OR	A
		JR	NZ, TC_MBRERR
		CALL	BUFCRC
		LD	A, (CNT)
		OR	A
		JR	NZ, TC_MBRCMP
		LD	(MBRCRC), HL
		JR	TC_MBRNEXT
TC_MBRCMP:
		LD	DE, (MBRCRC)
		OR	A
		SBC	HL, DE
		JR	Z, TC_MBRNEXT
		LD	A, (MISM)
		INC	A
		LD	(MISM), A
		JR	TC_MBRNEXT
TC_MBRERR:
		CALL	CF_REPORT
TC_MBRNEXT:
		LD	A, (CNT)
		INC	A
		LD	(CNT), A
		CP	16
		JR	NZ, TC_MBR
		LD	A, (MISM)
		OR	A
		JR	NZ, TC_MBRDIFF
		CALL	PR
		DB	'all reads identical', 0
		JR	TC_MBRSAME
TC_MBRDIFF:
		CALL	PR
		DB	CR, '  FAIL: 0x', 0
		CALL	HEXDUMP_A
		CALL	PR
		DB	' of 15 re-reads differ from the first', 0
		LD	A, 1
		LD	(CFERRS), A
TC_MBRSAME:
		; signature and partition 1 (from the last good read)
		LD	HL, (BUF+510)
		LD	DE, 0AA55H
		OR	A
		SBC	HL, DE
		JR	Z, TC_SIG
		CALL	PR
		DB	CR, '  FAIL: no 55AA signature, partition table not usable', CR, 0
		LD	A, 10H
		JP	ADDFAIL
TC_SIG:
		LD	HL, (BUF+446+8)
		LD	(PART), HL
		LD	HL, (BUF+446+10)
		LD	(PART+2), HL
		CALL	PR
		DB	CR, '  signature OK, partition 1 at LBA 0x', 0
		LD	HL, (PART+2)
		CALL	PHEX16
		LD	HL, (PART)
		CALL	PHEX16
		CALL	NEWLINE

		; b) boot sectors vs. the copy the ROM loaded at DC00H
		CALL	PR
		DB	'CF boot sectors vs. memory DC00H: ', 0
		XOR	A
		LD	(CNT), A
		LD	(MISM), A
TC_BOOT:
		LD	A, (CNT)
		CALL	SETLBA
		CALL	CF_READ
		OR	A
		JR	Z, TC_BOOTCMP
		CALL	CF_REPORT
		JR	TC_BOOTNEXT
TC_BOOTCMP:
		; DE = DC00H + CNT * 512
		LD	A, (CNT)
		ADD	A, A
		ADD	A, 0DCH
		LD	D, A
		LD	E, 0
		LD	HL, BUF
		LD	BC, 512
		LD	IY, 0			; differing bytes
TC_BC:
		LD	A, (DE)
		CP	(HL)
		JR	Z, TC_BCSAME
		INC	IY
TC_BCSAME:
		INC	HL
		INC	DE
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, TC_BC
		PUSH	IY
		POP	HL
		LD	A, H
		OR	L
		JR	Z, TC_BOOTNEXT
		LD	A, 1
		LD	(MISM), A
		CALL	MSGOK
		JR	Z, TC_BOOTNEXT
		CALL	PR
		DB	CR, '  sector 0x', 0
		LD	A, (CNT)
		CALL	HEXDUMP_A
		CALL	PR
		DB	': 0x', 0
		CALL	PHEX16
		CALL	PR
		DB	' bytes differ', 0
TC_BOOTNEXT:
		LD	A, (CNT)
		INC	A
		LD	(CNT), A
		CP	17
		JR	NZ, TC_BOOT
		LD	A, (MISM)
		OR	A
		JR	NZ, TC_BOOTBAD
		CALL	PR
		DB	'OK', CR, 0
		JR	TC_STRESS
TC_BOOTBAD:
		CALL	PR
		DB	CR, '  FAIL: card data differs from what the ROM loaded', CR, 0
		LD	A, 1
		LD	(CFERRS), A

		; c) NSTRESS sectors from the partition start, read twice
TC_STRESS:
		CALL	PR
		DB	'CF 64 sectors read twice: ', 0
		XOR	A
		LD	(MISM), A
		LD	(PMASK), A		; 0 = first round
TC_SROUND:
		XOR	A
TC_SSEC:
		LD	(CNT), A
		CALL	SETLBA
		CALL	CF_READ
		OR	A
		JR	Z, TC_SOK
		CALL	CF_REPORT
		LD	HL, 0FFFFH		; force a mismatch
		JR	TC_SSTORE
TC_SOK:
		CALL	BUFCRC
TC_SSTORE:
		; DE = &CRCTAB[round * NSTRESS + CNT]
		EX	DE, HL
		LD	A, (CNT)
		LD	L, A
		LD	H, 0
		ADD	HL, HL
		LD	A, (PMASK)
		OR	A
		JR	Z, TC_SR0
		LD	BC, NSTRESS*2
		ADD	HL, BC
TC_SR0:
		LD	BC, CRCTAB
		ADD	HL, BC
		LD	(HL), E
		INC	HL
		LD	(HL), D
		LD	A, (CNT)
		INC	A
		CP	NSTRESS
		JR	NZ, TC_SSEC
		LD	A, (PMASK)
		CPL
		LD	(PMASK), A
		OR	A
		JR	NZ, TC_SROUND
		; compare the rounds
		LD	HL, CRCTAB
		LD	DE, CRCTAB+NSTRESS*2
		LD	B, NSTRESS*2
		LD	C, 0
TC_SCMP:
		LD	A, (DE)
		CP	(HL)
		JR	Z, TC_SCSAME
		INC	C
TC_SCSAME:
		INC	HL
		INC	DE
		DJNZ	TC_SCMP
		LD	A, C
		OR	A
		JR	Z, TC_SDONE
		CALL	PR
		DB	CR, '  FAIL: the two reads differ (0x', 0
		CALL	HEXDUMP_A
		CALL	PR
		DB	' CRC bytes)', 0
		LD	A, 1
		LD	(CFERRS), A
TC_SDONE:
		CALL	PR
		DB	CR, '  most polls "ready but no DRQ" after a read command: 0x', 0
		LD	HL, (EARLYMAX)
		CALL	PHEX16
		CALL	NEWLINE
		LD	A, (CFERRS)
		OR	A
		JR	NZ, TC_BAD
		CALL	PR
		DB	'CF: OK', CR, 0
		RET
TC_BAD:
		CALL	PR
		DB	'CF: FAIL', CR, 0
		LD	A, 10H
		JP	ADDFAIL

; LBA = PART + A
SETLBA:
		LD	HL, (PART)
		LD	E, A
		LD	D, 0
		ADD	HL, DE
		LD	(LBA0), HL
		LD	HL, (PART+2)
		LD	DE, 0
		ADC	HL, DE
		LD	(LBA2), HL
		RET

; HL = CRC of BUF
BUFCRC:
		LD	HL, 0
		LD	DE, BUF
		LD	BC, 512
		JP	CRCBUF

; Read one sector at LBA0..3 into BUF, without trusting the card:
; timeouts on every wait, and the bytes it delivers are counted.
; Returns A = 0 OK, 1 busy before the command, 2 ERR bit (ERRREG),
; 3 no DRQ after the command, 4 wrong byte count (RDCOUNT),
; 5 busy during the data phase.
CF_READ:
		CALL	CF_NB
		OR	A
		LD	A, 1
		RET	NZ
		LD	A, (LBA0)
		OUT0	(CFREG3), A
		LD	A, (LBA0+1)
		OUT0	(CFREG4), A
		LD	A, (LBA2)
		OUT0	(CFREG5), A
		LD	A, (LBA2+1)
		AND	0FH
		OR	0E0H
		OUT0	(CFREG6), A
		LD	A, 1
		OUT0	(CFREG2), A
		LD	A, 20H
		OUT0	(CFREG7), A
		; wait for DRQ or ERR
		LD	HL, 0			; polls with BSY=0, DRQ=0, ERR=0
		LD	BC, 0
		LD	E, 8
CR_W:
		IN0	A, (CFREG7)
		BIT	7, A
		JR	NZ, CR_WT
		BIT	0, A
		JR	NZ, CR_ERR
		BIT	3, A
		JR	NZ, CR_DATA
		INC	HL
CR_WT:
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, CR_W
		DEC	E
		JR	NZ, CR_W
		CALL	CR_EARLY
		LD	A, 3
		RET
CR_DATA:
		CALL	CR_EARLY
		LD	HL, BUF
		LD	BC, 0			; bytes delivered
		LD	DE, 0			; busy polls
CR_RD:
		IN0	A, (CFREG7)
		BIT	7, A
		JR	Z, CR_RD1
		INC	DE
		LD	A, D
		OR	E
		JR	NZ, CR_RD
		LD	(RDCOUNT), BC
		LD	A, 5
		RET
CR_RD1:
		BIT	3, A
		JR	Z, CR_END
		IN0	A, (CFREG0)
		PUSH	AF
		LD	A, B
		CP	2
		JR	NC, CR_SKIP		; past 512: count, do not store
		POP	AF
		LD	(HL), A
		INC	HL
		JR	CR_CNT
CR_SKIP:
		POP	AF
CR_CNT:
		INC	BC
		LD	A, B
		CP	4			; 1024 bytes: runaway, stop
		JR	C, CR_RD
CR_END:
		LD	(RDCOUNT), BC
		IN0	A, (CFREG7)
		BIT	0, A
		JR	NZ, CR_ERR
		LD	A, B
		CP	2
		JR	NZ, CR_CNTBAD
		LD	A, C
		OR	A
		JR	NZ, CR_CNTBAD
		XOR	A
		RET
CR_CNTBAD:
		LD	A, 4
		RET
CR_ERR:
		IN0	A, (CFREG1)
		LD	(ERRREG), A
		LD	A, 2
		RET

; EARLYMAX = max(EARLYMAX, HL)
CR_EARLY:
		LD	DE, (EARLYMAX)
		PUSH	HL
		OR	A
		SBC	HL, DE
		POP	HL
		RET	C
		LD	(EARLYMAX), HL
		RET

; Wait until not busy. A = 0, or 1 after about two seconds.
CF_NB:
		LD	BC, 0
		LD	E, 8
CN_L:
		IN0	A, (CFREG7)
		BIT	7, A
		JR	Z, CN_OK
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, CN_L
		DEC	E
		JR	NZ, CN_L
		LD	A, 1
		RET
CN_OK:
		XOR	A
		RET

; A = CF_READ result (not 0)
CF_REPORT:
		LD	(TMPV), A
		LD	A, 1
		LD	(CFERRS), A
		CALL	MSGOK
		RET	Z
		CALL	PR
		DB	CR, '  LBA 0x', 0
		LD	HL, (LBA2)
		CALL	PHEX16
		LD	HL, (LBA0)
		CALL	PHEX16
		CALL	PR
		DB	': ', 0
		LD	A, (TMPV)
		CP	1
		JR	NZ, CRP2
		CALL	PR
		DB	'busy before the command', 0
		RET
CRP2:
		CP	2
		JR	NZ, CRP3
		CALL	PR
		DB	'ERR bit, error register 0x', 0
		LD	A, (ERRREG)
		JP	HEXDUMP_A
CRP3:
		CP	3
		JR	NZ, CRP4
		CALL	PR
		DB	'no DRQ after the read command', 0
		RET
CRP4:
		CP	4
		JR	NZ, CRP5
		CALL	PR
		DB	'card gave 0x', 0
		LD	HL, (RDCOUNT)
		CALL	PHEX16
		CALL	PR
		DB	' bytes, not 0200 (0400 = still sending)', 0
		RET
CRP5:
		CALL	PR
		DB	'went busy during the data phase', 0
		RET

;----------------------------------------------------------------------
; Helpers

; C:HL = physical address -> HL = logical address. Page 0 is common
; area 0; any other page goes in the window at 1000H via BBR.
MAPPHYS:
		LD	A, C
		RLCA
		RLCA
		RLCA
		RLCA
		AND	0F0H
		LD	B, A
		LD	A, H
		RRCA
		RRCA
		RRCA
		RRCA
		AND	0FH
		OR	B			; A = 4K page
		RET	Z
		DEC	A
		OUT0	(BBR), A
		LD	A, H
		AND	0FH
		OR	10H
		LD	H, A
		RET

; HL = CRC-16/ARC of BC bytes at DE, starting from HL
CRCBUF:
		LD	A, (DE)
		PUSH	BC
		CALL	CRC16_ARC_F
		POP	BC
		INC	DE
		DEC	BC
		LD	A, B
		OR	C
		JR	NZ, CRCBUF
		RET

; NZ if another detail line may be printed (and counts it)
MSGOK:
		LD	A, (NMSG)
		CP	MAXMSG
		JR	NC, MSGNO
		INC	A
		LD	(NMSG), A
		OR	A			; NZ
		RET
MSGNO:
		XOR	A			; Z
		RET

; FAILS |= A
ADDFAIL:
		LD	B, A
		LD	A, (FAILS)
		OR	B
		LD	(FAILS), A
		RET

; Inline string, all registers kept
PR:
		EX	(SP), HL
		PUSH	AF
PR_L:
		LD	A, (HL)
		INC	HL
		OR	A
		JR	Z, PR_E
		CALL	OUT_CHAR
		JR	PR_L
PR_E:
		POP	AF
		EX	(SP), HL
		RET

PHEX16:
		LD	A, H
		CALL	HEXDUMP_A
		LD	A, L
		JP	HEXDUMP_A

; C:HL as 5 hex digits + 'H'
PRPHYS:
		LD	A, C
		AND	0FH
		CALL	HEXDUMP_NIB
		CALL	PHEX16
		LD	A, 'H'
		JP	OUT_CHAR

; A (0..99) in decimal
PRDEC:
		LD	B, '0'-1
PD_L:
		INC	B
		SUB	10
		JR	NC, PD_L
		ADD	A, 10+'0'
		PUSH	AF
		LD	A, B
		CP	'0'
		CALL	NZ, OUT_CHAR
		POP	AF
		JP	OUT_CHAR

; " (D7 D3 ...)" for the bits set in A
PRBITS8:
		PUSH	AF
		CALL	PR
		DB	' (', 0
		LD	C, 0
		LD	B, 8
PB_L:
		RRCA
		JR	NC, PB_N
		PUSH	AF
		CALL	PR
		DB	' D', 0
		PUSH	BC
		LD	A, C
		CALL	PRDEC
		POP	BC
		POP	AF
PB_N:
		INC	C
		DJNZ	PB_L
		CALL	PR
		DB	' )', 0
		POP	AF
		RET

KBHIT:
		IN0	A, (ESCC_A_CTRL)
		AND	RxRDY_MASK
		RET
GETKEY:
		CALL	KBHIT
		JR	Z, GETKEY
		IN0	A, (ESCC_A_DATA)
		RET

		include "../utils_z180.asm"
		include "../../common/hexdump_z80.asm"

	IF $ > 0F200H
		error "diag code reaches F200H"
	ENDIF

;----------------------------------------------------------------------
; The ROM bootloader jumps here
		ORG	0F200H
		JP	START

; CRC-16/ARC of DIAG_BASE..IMG_CRC-1, patched in by crc.py: must stay
; the last initialized data
IMG_CRC:	DW	0FFFFH

;----------------------------------------------------------------------
; Variables: above the 17 loaded sectors (DC00H-FDFFH), so the loaded
; image stays as the ROM left it and test 6b can compare it with the card
		ORG	0FE00H
ROMSAV:		DS	16
PASSNO:		DS	2
FAILS:		DS	1
FORCE:		DS	1
LOOPING:	DS	1
SELFCRC:	DS	2
DBAD:		DS	1
LFAIL:		DS	1
LFAIL64:	DS	1
NLTV:		DS	1
NMSG:		DS	1
SUSP:		DS	3
IDX:		DS	1
JDX:		DS	1
TMPV:		DS	1
TMP3:		DS	3
PGNO:		DS	1
PMASK:		DS	1
RAMERR:		DS	2
CFERRS:		DS	1
MISM:		DS	1
CNT:		DS	1
MBRCRC:		DS	2
PART:		DS	4
LBA0:		DS	2		; LBA bits 0-15
LBA2:		DS	2		; LBA bits 16-31
ERRREG:		DS	1
RDCOUNT:	DS	2
EARLYMAX:	DS	2
VARS_END:
	IF VARS_END > STACK_TOP-64
		error "variables reach the stack"
	ENDIF
		END
