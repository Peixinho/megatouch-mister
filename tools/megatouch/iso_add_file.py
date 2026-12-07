"""Add a file to a copy of an ISO 9660 CD image (2048-byte sectors), e.g. a missing .LIB on a Megatouch CD.

Usage: python3 -I iso_add_file.py SRC.bin DST.bin FILE DIR NAME
  e.g. iso_add_file.py r07.bin r07_trivia.bin TPICS3.LIB MISC TPICS3.LIB
       iso_add_file.py r5i.bin r5i_fixed.bin SOL.SMK IDLESMK/ENGLISH TSOL.SMK

The file data is appended after the last sector; an entry is added (sorted) to DIR in both the primary
(ISO 9660) and Joliet directory trees, and the volume size is updated. SRC is not modified.
DIR may be nested (IDLESMK/ENGLISH). Limit: the directory sector that receives the entry must have room;
the script refuses otherwise.
"""
import shutil
import struct
import sys


def recs(d):
    i = 0
    while i < 2048 and d[i]:
        yield d[i:i + d[i]]
        i += d[i]


def main():
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    src, dst, fn, dirname, name = sys.argv[1:]
    shutil.copyfile(src, dst)
    f = open(dst, "r+b")

    def sec(n):
        f.seek(n * 2048)
        return bytearray(f.read(2048))

    def put(n, b):
        f.seek(n * 2048)
        f.write(b)

    data = open(fn, "rb").read()
    size = len(data)
    f.seek(0, 2)
    end = f.tell()
    if end % 2048:
        sys.exit("image size is not a multiple of 2048 (raw 2352-byte image?)")
    ext = end // 2048
    f.write(data + b"\0" * (-size % 2048))
    nsec = f.tell() // 2048

    for vd in range(16, 32):
        v = sec(vd)
        if v[0] == 255:
            break
        if v[1:6] != b"CD001" or v[0] not in (1, 2):
            continue
        joliet = v[0] == 2
        enc = (lambda s: s.encode("utf-16-be")) if joliet else (lambda s: s.encode())
        root = v[156:190]
        rext, rlen = struct.unpack("<I", root[2:6])[0], struct.unpack("<I", root[10:14])[0]
        target = (rext, rlen)
        for part in dirname.replace("\\", "/").strip("/").split("/"):
            found = None
            for s in range(target[1] // 2048):
                for e in recs(sec(target[0] + s)):
                    if e[25] & 2 and bytes(e[33:33 + e[32]]) == enc(part.upper()):
                        found = struct.unpack("<I", e[2:6])[0], struct.unpack("<I", e[10:14])[0]
            if not found:
                sys.exit(f"directory {dirname} not found ({'Joliet' if joliet else 'primary'})")
            target = found
        dext, dlen = target
        nm = enc(name.upper() + ";1")
        nsecs = dlen // 2048
        for s in range(nsecs):
            ents = list(recs(sec(dext + s)))
            names = [bytes(e[33:33 + e[32]]) for e in ents]
            if nm in names:
                sys.exit(f"{name} already in {dirname}")
            real = [n for n in names if n not in (b"\0", b"\1")]
            if not (real and real[-1] > nm) and s != nsecs - 1:
                continue
            pos = next((k for k, n in enumerate(names) if n not in (b"\0", b"\1") and n > nm), len(ents))
            if pos == 0:
                sys.exit("entry would start a directory sector; not supported")
            tmpl = ents[-1]
            ln = 33 + len(nm)
            ln += ln % 2
            r = bytearray(ln)
            r[0] = ln
            r[2:10] = struct.pack("<I", ext) + struct.pack(">I", ext)
            r[10:18] = struct.pack("<I", size) + struct.pack(">I", size)
            r[18:25] = tmpl[18:25]
            r[28:32] = tmpl[28:32]
            r[32] = len(nm)
            r[33:33 + len(nm)] = nm
            if sum(len(e) for e in ents) + ln > 2048:
                sys.exit("no room in the directory sector")
            ents.insert(pos, bytes(r))
            nd = b"".join(ents)
            put(dext + s, nd + b"\0" * (2048 - len(nd)))
            print(f"{'Joliet' if joliet else 'ISO9660'}: added {name} to {dirname}")
            break
        v = sec(vd)
        v[80:88] = struct.pack("<I", nsec) + struct.pack(">I", nsec)
        put(vd, v)
    print(f"{dst}: {nsec} sectors, {name} at sector {ext}, {size} bytes")


if __name__ == "__main__":
    main()
