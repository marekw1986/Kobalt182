# MP/M II for the Kobalt182 (Z80182) board
#
#   make            MPMLDR.COM, MPM.SYS (and SYSTEM.DAT)
#   make image      mpm.img: the CP/M 2.2 boot disk plus MP/M II
#   make map        print the MP/M II memory map
#   make test       boot the image in the simulator (tools/sim) and check it
#   make test-image mpm-test.img: mpm.img plus the hardware tests (TEST_TOOLS)
#   make test-hw    run the hardware tests in the simulator, without and
#                   with an injected CF/interrupt fault (see hwtest/README.md)
#   make fetch      download the DRI MP/M II V2.1 distribution
#   make clean      remove build results (keeps the download)
#   make distclean  also remove the download
#
# Tools: asl + p2bin (Macro Assembler AS), python3, curl, unzip,
#        cpmtools (mkfs.cpm, cpmcp) for the disk image.
#
# The board settings below go into both the XIOS and MPM.SYS.  Override
# on the command line, e.g.  make NCONS=2 CPU_HZ=33000000

CPU_HZ  ?= 12500000             # Z180 PHI clock, Hz (PRT0 tick timing)
TICKS   ?= 50                   # system tick rate, Hz
NCONS   ?= 1                    # consoles: 1 = ESCC A, 2 = ESCC A + B
BAUDB   ?= 9600                 # ESCC B baud rate (channel A keeps the boot loader's)
NBANKS  ?= 7                    # user memory banks (48K TPA each)
COMMON  ?= C0                   # common memory base page (hex, 4K multiple)
RSPS    ?= ABORT SCHED SPOOL MPMSTAT

empty :=
space := $(empty) $(empty)

DIST_URL := http://www.cpm.z80.de/download/mpm2dist.zip
DIST     := dist
BUILD    := build

ASL      := asl
P2BIN    := p2bin
PYTHON   := python3
DISKFMT  := polon-2k-8m

XIOS_DEFS := NCONS=$(strip $(NCONS)),BAUDB=$(strip $(BAUDB)),TICKS=$(strip $(TICKS)),CPU_HZ=$(strip $(CPU_HZ)),NBANKS=$(strip $(NBANKS)),COMMON=0$(strip $(COMMON))H

GENSYS_SET := --set consoles=$(strip $(NCONS)) --set ticks=$(strip $(TICKS)) \
	--set user_segments=$(strip $(NBANKS)) --set common_base=$(strip $(COMMON)) \
	--set "rsps=$(strip $(RSPS))"

# DRI modules that go into MPM.SYS
SYS_MODULES := RESBDOS.SPR XDOS.SPR BNKBDOS.SPR BNKXDOS.SPR TMP.SPR

# settings, so that changing one on the command line rebuilds
SETTINGS := $(BUILD)/settings.$(strip $(NCONS))-$(strip $(BAUDB))-$(strip $(TICKS))-$(strip $(CPU_HZ))-$(strip $(NBANKS))-$(strip $(COMMON))-$(subst $(space),_,$(strip $(RSPS)))

.PHONY: all image map fetch test test-image test-hw clean distclean

all: MPMLDR.COM MPM.SYS

#--------------------------------------------------------------------------
# DRI distribution (MP/M II V2.1): GENSYS modules, MPMLDR.COM, utilities
#--------------------------------------------------------------------------
fetch: $(DIST)/.unpacked

$(DIST)/.unpacked:
	mkdir -p $(DIST)
	curl -fsSL -o $(DIST)/mpm2dist.zip $(DIST_URL)
	cd $(DIST) && unzip -q -o mpm2dist.zip
	touch $@

$(addprefix $(DIST)/,$(SYS_MODULES) MPMLDR.COM): $(DIST)/.unpacked

$(BUILD):
	mkdir -p $(BUILD)

$(SETTINGS): | $(BUILD)
	rm -f $(BUILD)/settings.*
	touch $@

#--------------------------------------------------------------------------
# XIOS: two absolute assemblies (0000H and 0100H) -> BNKXIOS.SPR
#--------------------------------------------------------------------------
XIOS_SRC := bnkxios_z180.asm cf_mpm.asm ../../common/definitions.asm

$(BUILD)/bnkxios_%.bin: $(XIOS_SRC) $(SETTINGS)
	$(ASL) -q -cpu z180 -D RELOC=0$*H,$(XIOS_DEFS) -L -OLIST $(BUILD)/bnkxios_$*.lst \
		-o $(BUILD)/bnkxios_$*.p bnkxios_z180.asm
	$(P2BIN) -q -l '$$00' $(BUILD)/bnkxios_$*.p $@

$(BUILD)/BNKXIOS.SPR: $(BUILD)/bnkxios_0000.bin $(BUILD)/bnkxios_0100.bin tools/mkspr.py
	$(PYTHON) tools/mkspr.py $(BUILD)/bnkxios_0000.bin $(BUILD)/bnkxios_0100.bin $@

#--------------------------------------------------------------------------
# LDRBIOS at 1700H, overlaid on DRI's MPMLDR.COM
#--------------------------------------------------------------------------
LDRBIOS_SRC := ldrbios_z180.asm cf_mpm.asm ../../common/definitions.asm

$(BUILD)/ldrbios.bin: $(LDRBIOS_SRC) | $(BUILD)
	$(ASL) -q -cpu z180 -L -OLIST $(BUILD)/ldrbios.lst -o $(BUILD)/ldrbios.p ldrbios_z180.asm
	$(P2BIN) -q -l '$$00' $(BUILD)/ldrbios.p $@

# MPMLDR.COM = DRI loader + loader BDOS (0100H..16FFH) + our LDRBIOS
MPMLDR.COM: $(DIST)/MPMLDR.COM $(BUILD)/ldrbios.bin
	$(PYTHON) -c "import sys; l=open(sys.argv[1],'rb').read(); b=open(sys.argv[2],'rb').read(); \
		assert len(l) >= 0x1600, 'short MPMLDR.COM'; \
		o=l[:0x1600]+b; o+=bytes(-len(o)%128); open(sys.argv[3],'wb').write(o)" \
		$(DIST)/MPMLDR.COM $(BUILD)/ldrbios.bin $@

#--------------------------------------------------------------------------
# MPM.SYS
#--------------------------------------------------------------------------
GENSYS_DEPS := gensys.cfg tools/gensys.py $(BUILD)/BNKXIOS.SPR $(SETTINGS) \
	$(addprefix $(DIST)/,$(SYS_MODULES) MPMLDR.COM)

MPM.SYS SYSTEM.DAT &: $(GENSYS_DEPS)
	rm -rf $(BUILD)/sys && mkdir -p $(BUILD)/sys
	cp $(addprefix $(DIST)/,$(SYS_MODULES)) $(BUILD)/BNKXIOS.SPR $(BUILD)/sys/
	for r in $(RSPS); do cp $(DIST)/$$r.RSP $(BUILD)/sys/; \
		if [ -f $(DIST)/$$r.BRS ]; then cp $(DIST)/$$r.BRS $(BUILD)/sys/; fi; done
	$(PYTHON) tools/gensys.py -c gensys.cfg -d $(BUILD)/sys -o MPM.SYS \
		--system-dat SYSTEM.DAT --loader $(DIST)/MPMLDR.COM $(GENSYS_SET) \
		--map > $(BUILD)/mpm.map
	cat $(BUILD)/mpm.map

map: MPM.SYS
	@cat $(BUILD)/mpm.map

#--------------------------------------------------------------------------
# Disk image: CP/M 2.2 boot partition with MPMLDR.COM, MPM.SYS and the
# MP/M II utilities.  Boot CP/M, then type MPMLDR.
#--------------------------------------------------------------------------
../cpm22.bin:
	$(MAKE) -C .. cpm22.bin

# Programs and games the CP/M image (../Makefile, poloncpm.img) carries
# too, relative to the CP/M directory; missing ones are skipped
EXTRA_DIRS ?= adventure/adv-B03 basic zork1

# MP/M II compatibility attributes for CP/M 2.2 programs, as FILE:ATTRS
# (cpmchattr digits 1-4 = F1'-F4'; gensys.cfg must enable them):
#   F1' open files read-only by default     F2' partial close by default
#   F3' close despite an FCB checksum error F4' no FCB checksum checks
# Without F3', ZORK1 RESTORE fails with "Close Checksum Error".
COMPAT ?= ZORK1.COM:3

image: mpm.img

mpm.img: ../cpm22.bin MPMLDR.COM MPM.SYS SYSTEM.DAT $(DIST)/.unpacked Makefile \
		$(wildcard $(addprefix ../,$(addsuffix /*,$(EXTRA_DIRS))))
	rm -f $@
	cd .. && mkfs.cpm -f $(DISKFMT) -b cpm22.bin MPM/$@
	cd .. && cpmcp -f $(DISKFMT) MPM/$@ ./filesystem/* 0:
	for d in $(EXTRA_DIRS); do \
		[ -d ../$$d ] || { echo "skipping missing ../$$d"; continue; }; \
		(cd .. && cpmcp -f $(DISKFMT) MPM/$@ ./$$d/* 0:) || exit 1; \
	done
	cpm_has() { ls ../filesystem | tr a-z A-Z | grep -qx "$$1"; }; \
	for f in $(DIST)/*.PRL $(DIST)/*.RSP $(DIST)/*.BRS $(DIST)/*.SPR $(DIST)/*.COM; do \
		n=$$(basename $$f); [ $$n = MPMLDR.COM ] && continue; \
		cpm_has $$n && continue; \
		(cd .. && cpmcp -f $(DISKFMT) MPM/$@ MPM/$$f 0:) || exit 1; \
	done
	cd .. && cpmcp -f $(DISKFMT) MPM/$@ MPM/MPMLDR.COM MPM/MPM.SYS MPM/SYSTEM.DAT \
		MPM/$(BUILD)/BNKXIOS.SPR 0:
	for c in $(COMPAT); do \
		f=$$(echo $${c%%:*} | tr A-Z a-z); \
		(cd .. && cpmls -f $(DISKFMT) MPM/$@ 0:$$f) 2>/dev/null | grep -q .  || { echo "COMPAT: no $$f, skipped"; continue; }; \
		(cd .. && cpmchattr -f $(DISKFMT) MPM/$@ $${c#*:} 0:$$f) || exit 1; \
	done
	# MP/M finds user-0 commands from the other user areas (console n
	# starts in user n) only when they have the SYS attribute
	for f in $(DIST)/*.PRL $(DIST)/*.COM; do n=$$(basename $$f); \
		[ $$n = MPMLDR.COM ] && continue; cpm_has() { ls ../filesystem | tr a-z A-Z | grep -qx "$$1"; }; \
		cpm_has $$n && continue; \
		(cd .. && cpmchattr -f $(DISKFMT) MPM/$@ s 0:$$n) || exit 1; \
	done

#--------------------------------------------------------------------------
# Boot CP/M -> MPMLDR -> MP/M II in a simulated Kobalt182 and run a short
# session (file copy, CP/M program in a user bank); about a minute.
#--------------------------------------------------------------------------
test: mpm.img
	$(PYTHON) tools/sim/mpmtest.py --consoles $(strip $(NCONS)) mpm.img ../cpm22.bin

#--------------------------------------------------------------------------
# Hardware tests (CP/M 2.2 .COM programs, hwtest/) and mpm-test.img, a
# copy of mpm.img with them added.  build/hwtest/*.HEX are Intel HEX
# copies for sending over the console (PIP X.HEX=CON:, then LOAD X).
#--------------------------------------------------------------------------
HWTEST     := $(BUILD)/hwtest
HWTEST_SRC := hwtest/util.asm cf_mpm.asm ../../common/definitions.asm
TEST_TOOLS ?= $(HWTEST)/CFTEST.COM $(HWTEST)/PORTTEST.COM

# $(call HWASM,NAME): assemble $< into $(HWTEST)/NAME.COM and NAME.HEX
define HWASM
	mkdir -p $(HWTEST)
	$(ASL) -q -cpu z180 -D CPU_HZ=$(strip $(CPU_HZ)),TICKS=$(strip $(TICKS)) \
		-L -OLIST $(HWTEST)/$(1).lst -o $(HWTEST)/$(1).p $<
	$(P2BIN) -q -l '$$00' -r '$$100-$$' $(HWTEST)/$(1).p $(HWTEST)/$(1).COM
	p2hex -q -F Intel -r '$$100-$$' $(HWTEST)/$(1).p $(HWTEST)/$(1).HEX
endef

$(HWTEST)/CFTEST.COM $(HWTEST)/CFTEST.HEX &: hwtest/cftest.asm $(HWTEST_SRC) $(SETTINGS)
	$(call HWASM,CFTEST)

$(HWTEST)/PORTTEST.COM $(HWTEST)/PORTTEST.HEX &: hwtest/porttest.asm $(HWTEST_SRC) $(SETTINGS)
	$(call HWASM,PORTTEST)

test-image: mpm-test.img

mpm-test.img: mpm.img $(TEST_TOOLS)
	rm -f $@ $@.tmp
	cp mpm.img $@.tmp
	cd .. && cpmcp -f $(DISKFMT) MPM/$@.tmp $(abspath $(TEST_TOOLS)) 0:
	mv $@.tmp $@

# CP/M: CFTEST, PORTTEST; MP/M: CFTEST refuses, PORTTEST.  The second run
# injects the POLON 7880 fault, which the tests must find.
test-hw: mpm-test.img
	$(PYTHON) tools/sim/hwtest.py mpm-test.img ../cpm22.bin
	$(PYTHON) tools/sim/hwtest.py --cf-irq-fault mpm-test.img ../cpm22.bin

#--------------------------------------------------------------------------
clean:
	rm -rf $(BUILD) MPMLDR.COM MPM.SYS SYSTEM.DAT mpm.img mpm-test.img

distclean: clean
	rm -rf $(DIST)
