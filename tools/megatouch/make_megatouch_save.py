"""Create a core save file (savestates/AO486/<rom name>_1.ss) preloaded with an NVRAM image.

Usage: python3 -I make_megatouch_save.py <nvram.bin | mame_set.zip> <output.ss>
  e.g. make_megatouch_save.py mtchxlgld.zip megatouch_xlgold_1.ss   (uses u12-nvram-ds1235)

Save layout (CONF_STR SS3FD00000): 64 KB, header dwords (counter, 0x3FFE), NVRAM (32 KB DS1235)
at +0x8000, stored inverted (an erased all-zero save reads as 0xFF).
"""
import struct
import sys
import zipfile


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, dst = sys.argv[1:]
    if src.lower().endswith(".zip"):
        nv = zipfile.ZipFile(src).read("u12-nvram-ds1235")
    else:
        nv = open(src, "rb").read()
    if len(nv) != 0x8000:
        sys.exit(f"NVRAM must be 32768 bytes, got {len(nv)}")
    chk = (sum(nv[:0x7FFE]) - 1) & 0xFFFF
    if nv[0x7FFE] | nv[0x7FFF] << 8 != chk:
        print("warning: NVRAM checksum at 0x7FFE does not match; the game will re-initialise it")
    ss = bytearray(0x10000)
    ss[0:8] = struct.pack("<II", 4, 0x3FFE)
    ss[0x8000:] = bytes(255 - b for b in nv)
    open(dst, "wb").write(ss)
    print(f"wrote {dst}")


if __name__ == "__main__":
    main()
