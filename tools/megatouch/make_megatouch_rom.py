"""Build the Megatouch XL ROM bundle loaded by the core's OSD ("Load Megatouch ROM").

Usage: python3 -I make_megatouch_rom.py <mame_set.zip> <output.rom> [--blank-board]
  mtchxl6k.zip  -> megatouch_xl6000.rom
  mtchxlgld.zip -> megatouch_xlgold.rom
  mtchxl5k.zip  -> megatouch_super5000.rom
  mtouchxl.zip  -> megatouch_xl1997.rom
  --blank-board fills the board ROM with 0xFF so the BIOS boots the hard disk (XL Titanium HDD image).

Layout (must match rtl/soc/merit/merit_loader.sv):
  0x000000-0x0FFFFF  I/O board ROM (sa3014-04_u12-r00.u12 or sa3014-03_u12-r3, 1MB)
  0x100000-0x17FFFF  flash image, erased (0xFF)
  0x180000-0x1800BF  DS1205 key image ("multikey", 192 bytes)
"""
import hashlib
import sys
import zipfile

# known MAME dumps (sha1); others are accepted with a warning
KNOWN = {
    "186eb052cb9b77ffe6ee4cb50c1b580532fd8f47": "sa3014-04_u12-r00.u12 (XL 6000 / Gold)",
    "83557dc604b2c7e8ab0787a3c3d73e1fb2556515": "multikey XL 6000",
    "c91dcafd8138d504acdc6ce9621f6cc3119cdb67": "multikey XL Gold",
    "351a3ae14c335ac0b52e6f4976f9819c11a668f9": "sa3014-03_u12-r3 (Super 5000)",
    "b31f05c3819c74a29a46bbcf4de3722bae874df2": "multikey Super 5000",
    "be7f5cab5b6565f7bf8066282cfe3b42c7d7b7fd": "multikey XL R1 (1997, MAME bad dump, works)",
}
BOARD = ("sa3014-04_u12-r00.u12", "sa3014-03_u12-r3")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    blank = "--blank-board" in sys.argv
    if len(args) != 2:
        sys.exit(__doc__)
    src, dst = args
    with zipfile.ZipFile(src) as z:
        names = {n.lower(): n for n in z.namelist()}
        board = next((b for b in BOARD if b in names), None)
        if not board or "multikey" not in names:
            sys.exit(f"{src}: needs multikey and one of {BOARD}")
        parts = {}
        for name, size in ((board, 0x100000), ("multikey", 192)):
            data = z.read(names[name])
            if len(data) != size:
                sys.exit(f"{name}: size {len(data)}, expected {size}")
            sha1 = hashlib.sha1(data).hexdigest()
            print(f"{name}: {KNOWN.get(sha1, 'unknown dump, sha1 ' + sha1)}")
            parts[name] = data

    bundle = b"\xff" * 0x100000 if blank else parts[board]
    bundle += b"\xff" * 0x80000 + parts["multikey"]
    with open(dst, "wb") as f:
        f.write(bundle)
    print(f"wrote {dst}: {len(bundle)} bytes")


if __name__ == "__main__":
    main()
