# Kobalt182 hardware diagnostic, booted by the ROM in place of CP/M.
#   make            diag.bin (boot tracks) and diag.img (CP/M partition
#                   image with diag.bin on its boot tracks, no files)

all: diag.img

diag.p diag.lst: diag.asm ../utils_z180.asm ../../common/definitions.asm ../../common/hexdump_z80.asm
	asl -o diag.p -L -OLIST diag.lst diag.asm -cpu z180

diag.bin: diag.p ../crc.py
	p2bin -l '$$00' diag.p diag.bin
	python3 ../crc.py --patch diag.bin || { rm -f diag.bin; exit 1; }
	@test `stat -c %s diag.bin` -le 8704 || { echo "diag.bin is over 17 sectors"; rm -f diag.bin; exit 1; }

# mkfs.cpm reads the polon-2k-8m definition from ../diskdefs
diag.img: diag.bin
	rm -f diag.img
	cd .. && mkfs.cpm -f polon-2k-8m -b diag/diag.bin diag/diag.img

clean:
	rm -f diag.p diag.lst diag.bin diag.img
