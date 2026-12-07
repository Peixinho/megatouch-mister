#!/usr/bin/env python3
"""Megatouch remote: play the ao486 Megatouch core from a tablet browser.

Runs on the MiSTer (ARM side). Serves a web page with the live game screen; touches on the page are
sent back and injected as MiSTer pointer (mouse) input, which the core turns into MicroTouch touches.

  python3 megatouch_remote.py [port]          (default port 8080)

Screen capture (no core support needed):
  - 16-bit screens: the core framebuffer in DDR at 0x3F800000, RGB565, 640x480.
  - 256-colour screens: same framebuffer, 8 bits per pixel; the palette is read from the game's own memory.
    Every Megatouch build sets the VGA palette through one routine (mov dx,3C9h / dec dx / out ...) that is
    always called as "push dword [palptr]; call setpal". The routine is found in guest RAM, the pointer
    variable is taken from a relocated caller, and the DOS extender's linear->physical offset is found by
    checking which page-aligned offset makes nearby string references point at text.
  - 8-bit vs 16-bit is decided from the data: in a 16-bit picture, byte i and byte i+1280 (next row) match
    far more often than byte i and byte i+640 (same row, 320 pixels right); in an 8-bit picture it is the
    other way round.
  - Text mode (BIOS mode 3, during boot) is sent as 80x25 characters.

Sound and the on/off switch come from the core (OSD "Tablet remote", build 16+): while it is On, the cache
copies every sample the CS4231 codec plays into a DDR ring at 0x3FE00000 (16384 words of two stereo
16-bit samples) and keeps a header at 0x3FE20000: {count, 'MTAU'} {rate, dropped, flags, heartbeat}.
The page is only served while that header is alive and says On.
"""
import fcntl
import json
import mmap
import os
import struct
import sys
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

GUEST = 0x30000000          # guest physical address 0 in HPS address space
FB = 0x3F800000             # core framebuffer (vga_start_addr assumed 0)
W, H = 640, 480
HERE = os.path.dirname(os.path.abspath(__file__))

memfd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
ram = mmap.mmap(memfd, 0x1000000, mmap.MAP_SHARED, mmap.PROT_READ, offset=GUEST)   # first 16 MB
fbm = mmap.mmap(memfd, 0x400000, mmap.MAP_SHARED, mmap.PROT_READ, offset=FB)      # whole VGA area (4 MB)
AUD = 0x3FE00000            # core audio ring (64-bit words) + header at +0x20000
RING_WORDS = 16384
NO_SWITCH = "--no-switch" in sys.argv
LOG_TOUCH = "--log-touch" in sys.argv     # print every touch down/up (page coordinates, 640x480)     # cores older than the OSD option: always on, no sound
aud = mmap.mmap(memfd, 0x22000, mmap.MAP_SHARED, mmap.PROT_READ, offset=AUD)   # ring, header, palette


# ---------------------------------------------------------------- core link (switch + sound)

class Core:
    def __init__(self):
        self.last = None
        self.changed = 0

    def header(self):
        count, magic, rate, dropped, flags, hb_lo, hb_hi = struct.unpack_from("<I4sHHBBH", aud, 0x20000)
        return magic == b"MTAU", count, rate, flags & 1, (hb_hi << 8) | hb_lo

    def fb(self):
        """(mode, byte offset in fbm) from header word 2 (build 17+), or None if the core doesn't report it"""
        if not self.header()[0]:
            return None
        base, wh, fmt = struct.unpack_from("<IIB", aud, 0x20010)[0], struct.unpack_from("<I", aud, 0x20014)[0], aud[0x20017]
        en, fmt = fmt >> 7, fmt & 7
        if not FB <= base < FB + 0x400000 - W * H * 2 or (wh & 0xFFF, (wh >> 12) & 0xFFF) != (W, H):
            return None
        if not en:
            return 3, 0
        return {3: 1, 4: 2}.get(fmt), base - FB

    def palette(self):
        """768-byte 8-bit RGB table copied by the core (build 17+), or None"""
        if not self.header()[0] or aud[0x2001C:0x20020] != b"MPAL" or not struct.unpack_from("<I", aud, 0x20018)[0]:
            return None
        for _ in range(3):                                      # retry if a copy finished while reading
            n = struct.unpack_from("<I", aud, 0x20018)[0]
            ents = struct.unpack_from("<256I", aud, 0x21000)
            if struct.unpack_from("<I", aud, 0x20018)[0] == n:
                break
        lut = bytearray(768)
        for i, e in enumerate(ents):
            for j, sh in enumerate((12, 6, 0)):
                c = (e >> sh) & 63
                lut[i * 3 + j] = (c << 2) | (c >> 4)
        return bytes(lut)

    def state(self):
        """'on', 'off' (OSD switch) or 'nocore' (Megatouch core with the remote option not running)"""
        if NO_SWITCH:
            return "on"
        ok, count, rate, on, hb = self.header()
        now = time.time()
        if (count, hb) != self.last:
            self.last, self.changed = (count, hb), now
        if not ok or now - self.changed > 1.5:
            return "nocore"
        return "on" if on else "off"

    def audio(self, after):
        """PCM (s16le stereo) from word count `after` up to now, long-polled for ~40 ms of sound"""
        t0 = time.time()
        while True:
            ok, count, rate, on, hb = self.header()
            if not ok:                                         # core without the audio tap: silence
                time.sleep(0.5)
                return struct.pack("<2sHIII", b"MA", 0, 22050, 0, 0)
            rate = rate or 22050
            behind = (count - after) & 0xFFFFFFFF
            if after == 0 or behind > RING_WORDS - 1024:      # new client or too far behind: start near now
                after = (count - min(count, rate // 20)) & 0xFFFFFFFF
                behind = (count - after) & 0xFFFFFFFF
            if behind * 2 >= rate // 25 or time.time() - t0 > 0.5:
                break
            time.sleep(0.01)
        out = bytearray()
        w = after
        while w != count:
            i = w % RING_WORDS
            n = min((count - w) & 0xFFFFFFFF, RING_WORDS - i)
            out += aud[i * 8:(i + n) * 8]
            w = (w + n) & 0xFFFFFFFF
        return struct.pack("<2sHIII", b"MA", 0, rate, after, count) + bytes(out)


# ---------------------------------------------------------------- palette

SETPAL = b"\x66\xba\xc9\x03\x66\x4a"           # mov dx,3C9h ; dec dx


def _printable(b):
    return len(b) == 4 and all(32 <= c < 127 for c in b)


class Palette:
    def __init__(self):
        self.var = None          # linear address of the palette pointer variable
        self.off = None          # linear - physical
        self.next_try = 0

    def find(self):
        d = ram[:]
        found = []
        i = d.find(SETPAL)
        while i >= 0:
            fn = d.rfind(b"\x55\x8b\xec", max(0, i - 48), i)
            if fn >= 0:
                vars_ = {}
                j = d.find(b"\xff\x35")
                while j >= 0:
                    if d[j + 6] == 0xE8 and j + 11 + struct.unpack_from("<i", d, j + 7)[0] == fn:
                        v = struct.unpack_from("<I", d, j + 2)[0]
                        if v >= 0x100000:                      # relocated copy only
                            vars_[v] = vars_.get(v, 0) + 1
                    j = d.find(b"\xff\x35", j + 1)
                if vars_:
                    found.append((fn, max(vars_, key=vars_.get)))
            i = d.find(SETPAL, i + 1)
        for fn, var in found:
            # 32-bit immediates near the routine that look like data addresses
            lo, hi = max(0, fn - 0x60000), min(len(d) - 5, fn + 0x60000)
            refs = set()
            for op in (b"\xb8", b"\xba", b"\x68", b"\xbb", b"\xbe"):
                k = d.find(op, lo, hi)
                while k >= 0:
                    v = struct.unpack_from("<I", d, k + 1)[0]
                    if abs(v - var) < 0x40000:
                        refs.add(v)
                    k = d.find(op, k + 1, hi)
            refs = list(refs)[:400]
            if len(refs) < 20:
                continue
            # RAM can hold several copies of the data (e.g. the EXE on the RAM disk); the live one is where
            # the variable holds a pointer to a valid 6-bit palette.
            cands = []
            for phys in range(fn & ~0xFFF, min(len(d), fn + 0x800000), 0x1000):
                off = (var & ~0xFFF) - phys
                score = 0
                for v in refs:
                    p = v - off
                    if 0 <= p < len(d) - 4 and _printable(d[p:p + 4]):
                        score += 1
                if score > len(refs) // 4:
                    cands.append((score, off))
            for score, off in sorted(cands, reverse=True):
                if self.valid(d, var, off):
                    self.var, self.off = var, off
                    print(f"palette: routine {fn:#x} var {var:#x} offset {off:#x} score {score}/{len(refs)}",
                          flush=True)
                    return True
        return False

    @staticmethod
    def valid(d, var, off):
        pv = var - off
        if not 0 <= pv < len(d) - 4:
            return False
        p = struct.unpack_from("<I", d, pv)[0] - off
        if not 0 <= p < len(d) - 768:
            return False
        pal = d[p:p + 768]
        return max(pal) < 64 and len(set(pal)) > 8

    def get(self):
        for attempt in (0, 1):
            if self.var is not None:
                pv = self.var - self.off
                if 0 <= pv < len(ram) - 4:
                    p = struct.unpack_from("<I", ram, pv)[0] - self.off
                    if 0 <= p < len(ram) - 768:
                        pal = ram[p:p + 768]
                        if max(pal) < 64 and any(pal):
                            return pal
            if attempt == 0 and time.time() >= self.next_try:
                self.next_try = time.time() + 20
                print("palette: searching", flush=True)
                self.var = None
                self.find()
        return None


# ---------------------------------------------------------------- capture

def match(buf, d, rows):
    """fraction of sampled bytes i with buf[i] == buf[i + d]"""
    m = n = 0
    for y in rows:
        o = y * 1280
        x, z = buf[o:o + 1280:5], buf[o + d:o + d + 1280:5]
        m += sum(1 for p, q in zip(x, z) if p == q)
        n += len(z)
    return m / max(n, 1)


class Capture:
    def __init__(self):
        self.pal = Palette()
        self.mode = 1            # 1 = 8bpp, 2 = 16bpp, 3 = text
        self.seq = 0
        self.cur = None              # (mode, lut, rows)
        self.hist = []               # (seq, changed rows or None = all)
        self.cond = threading.Condition()
        self.cache = {}              # (after, seq) -> packet
        self.cache_lock = threading.Lock()
        self.last_client = 0
        self.prev_b = self.snap_a = None
        self.t_b = 0.0
        self.pending = None

    def detect(self, buf):
        rows = range(8, 232, 24)                   # rows of a 16bpp picture (1280 bytes each)
        # 8bpp: i+1 (next pixel) and i+640 (next row) match best.
        # 16bpp: i+2 (same byte of next pixel) and i+1280 (next row) match best.
        s8 = match(buf, 1, rows) + match(buf, 640, rows)
        s16 = match(buf, 2, rows) + match(buf, 1280, rows)
        # Which halves of the 16bpp-sized buffer change: an 8bpp screen only uses the first half. If the second
        # half has stayed the same for a while and the first half has since changed a lot (the game may draw
        # the new screen over several grabs), it is 8bpp; a change in the second half means 16bpp. This
        # decides screens the texture test can't (e.g. the calibration screen's random-dot background).
        a, b = fbm[0:W * H:97], fbm[W * H:W * H * 2:97]
        now = time.time()
        b_changed = b != self.prev_b
        if b_changed:
            self.prev_b, self.snap_a, self.t_b = b, a, now
        # (a 16bpp screen being drawn top to bottom also looks like this for a moment, hence the long wait
        # and the texture check)
        repainted = now - self.t_b > 1.5 and s16 - s8 < 0.05 and \
            sum(1 for p, q in zip(a, self.snap_a) if p != q) > len(a) // 3
        if s16 - s8 > 0.15:
            want = 2
        elif s8 - s16 > 0.02 or repainted:
            want = 1
        elif b_changed:
            want = 2
        else:
            want = self.mode
        # switch only when two grabs in a row agree
        if want != self.mode:
            if self.pending == want:
                self.mode = want
            self.pending = want
        else:
            self.pending = None

    # Frames are kept as a list of rows. Each new frame records which rows changed, so a client that is
    # only a few frames behind gets just those rows (most screens change in small areas).
    HIST = 60

    def grab(self):
        if ram[0x449] == 3:
            mode, lut, rows = 3, b"", [ram[0xB8000:0xB8000 + 4000]]
        else:
            info = core.fb() if not NO_SWITCH else None
            if info and info[0] in (1, 2):                      # the core says what it shows (build 17+)
                self.mode, off = info
                buf = fbm[off:off + W * H * self.mode]
            else:                                               # older core: guess from the data
                buf = fbm[:W * H]
                self.detect(buf)
                if self.mode == 2:
                    buf = fbm[:W * H * 2]
            rb = W * self.mode
            rows = [buf[y * rb:(y + 1) * rb] for y in range(H)]
            mode, lut = self.mode, b""
            if mode == 1:
                lut = core.palette() if not NO_SWITCH else None   # the core's own DAC palette (build 17+)
                if lut is None:                                    # older core: the game's copy in RAM
                    pal = self.pal.get() or bytes(range(256)) * 3
                    lut = bytes(min(255, (c & 63) * 255 // 63) for c in pal)
        old = self.cur
        if old is None or old[0] != mode or len(old[2]) != len(rows):
            changed = None                                      # everything
        else:
            changed = [y for y in range(len(rows)) if rows[y] != old[2][y]]
            if not changed and lut == old[1]:
                return
        with self.cond:
            self.seq += 1
            self.cur = (mode, lut, rows)
            self.hist.append((self.seq, changed))
            del self.hist[:-self.HIST]
            self.cond.notify_all()

    # Compressing costs the MiSTer's ARM 40-60 ms for a typical update and 130-300 ms for a full screen, which
    # was most of the delay between a tap and seeing the result. Updates up to RAW_MAX bytes are sent as they
    # are (a LAN carries 200 KB in a few ms); bigger ones are compressed. Packets are cached, so several open
    # pages that are at the same frame cost one packet, not one each.
    RAW_MAX = 200 * 1024

    def packet(self, after):
        with self.cache_lock:
            hit = self.cache.get((after, self.seq))
        if hit is not None:
            return hit
        seq, pk = self._packet(after)
        with self.cache_lock:
            self.cache[(after, seq)] = pk
            while len(self.cache) > 8:
                del self.cache[next(iter(self.cache))]
        return pk

    def _packet(self, after):
        """frame data for a client that has frame `after` (0 = none): changed rows only when possible"""
        with self.cond:
            if self.cur is None:
                return 0, b""
            mode, lut, rows = self.cur
            seq = self.seq
            if after == seq:                                    # nothing new (long poll timed out)
                return seq, struct.pack("<2sBBHHIH", b"MT", mode, 2, W, H, seq, 0)
            need = set()
            if after and mode != 3 and self.hist and self.hist[0][0] <= after + 1 and after < seq:
                for s, ch in self.hist:
                    if s > after:
                        if ch is None:
                            need = None
                            break
                        need.update(ch)
            else:
                need = None
        ys = range(len(rows)) if need is None else sorted(need)
        runs = []
        for y in ys:
            if runs and runs[-1][0] + runs[-1][1] == y:
                runs[-1][1] += 1
            else:
                runs.append([y, 1])
        body = lut + b"".join(rows[y] for y in ys)
        raw = len(body) <= self.RAW_MAX
        hdr = struct.pack("<2sBBHHIH", b"MT", mode, (need is not None) | (0x80 if raw else 0), W, H, seq, len(runs))
        return seq, hdr + b"".join(struct.pack("<HH", a, n) for a, n in runs) + (body if raw else zlib.compress(body, 1))

    def run(self):
        grabs, stat_t, stat_seq, busy = 0, time.time(), 0, 0.0
        while True:
            if time.time() - stat_t >= 30 and grabs:
                print(f"capture: {grabs / (time.time() - stat_t):.1f} grabs/s, "
                      f"{(self.seq - stat_seq) / (time.time() - stat_t):.1f} new frames/s, "
                      f"{busy * 1000 / grabs:.0f} ms per grab, mode {self.mode}", flush=True)
                grabs, stat_t, stat_seq, busy = 0, time.time(), self.seq, 0.0
            if time.time() - self.last_client < 10 and core.state() == "on":
                t = time.time()
                grabs += 1
                try:
                    self.grab()
                except Exception as e:          # keep serving whatever happens
                    print("capture error:", e, flush=True)
                busy += time.time() - t
                time.sleep(max(0.01, 0.04 - (time.time() - t)))
            else:
                time.sleep(0.2)


# ---------------------------------------------------------------- input

class Input:
    UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_RELBIT = 0x40045564, 0x40045565, 0x40045566
    UI_DEV_CREATE = 0x5501
    EV_SYN, EV_KEY, EV_REL = 0, 1, 2
    BTN_LEFT = 0x110
    KEYS = {"setup": 60, "calibrate": 61, "coin": 6}

    def __init__(self):
        self.lock = threading.Lock()
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        for b in (self.EV_KEY, self.EV_REL):
            fcntl.ioctl(self.fd, self.UI_SET_EVBIT, b)
        fcntl.ioctl(self.fd, self.UI_SET_KEYBIT, self.BTN_LEFT)
        for k in self.KEYS.values():
            fcntl.ioctl(self.fd, self.UI_SET_KEYBIT, k)
        for r in (0, 1):
            fcntl.ioctl(self.fd, self.UI_SET_RELBIT, r)
        os.write(self.fd, struct.pack("80sHHHHI", b"megatouch-remote", 3, 0x1234, 0x5680, 1, 0) + b"\0" * 1024)
        fcntl.ioctl(self.fd, self.UI_DEV_CREATE)
        self.x = self.y = None          # pointer position in counts (0..1023), None = unknown
        self.down = False

    def ev(self, t, c, v):
        os.write(self.fd, struct.pack("llHHi", 0, 0, t, c, v))

    def syn(self):
        self.ev(self.EV_SYN, 0, 0)

    # MiSTer adds up mouse motion and sends it to the core in packets clamped to +-127 (user_io.cpp), dropping
    # the rest. If its main loop is late, several of our events merge into one packet, so the steps towards
    # the target are kept small enough that even three merged ones stay below the clamp. The move to the
    # corner can use big steps: overshooting there is harmless.
    def rel(self, dx, dy, step=40):
        while dx or dy:
            sx, sy = max(-step, min(step, dx)), max(-step, min(step, dy))
            self.ev(self.EV_REL, 0, sx)
            self.ev(self.EV_REL, 1, sy)
            self.syn()
            dx -= sx
            dy -= sy
            time.sleep(0.004)

    def goto(self, gx, gy, resync):
        tx = max(0, min(1023, int(gx * 1024 / W)))
        ty = max(0, min(1023, int(gy * 1024 / H)))
        if resync or self.x is None:
            self.rel(-1200, -1200, step=120)
            self.x = self.y = 0
            time.sleep(0.01)
        self.rel(tx - self.x, ty - self.y)
        self.x, self.y = tx, ty

    touches = 0
    # A quick tap on the tablet sends down and up almost together; the game reads the touchscreen at its own
    # pace and misses touches that short (seen as "tap twice", worst when entering names). Each touch is held
    # for at least MIN_HOLD and followed by a short gap before the next one.
    MIN_HOLD, MIN_GAP = 0.10, 0.05
    t_down = t_up = 0.0

    def touch(self, kind, gx, gy):
        if kind != "move" and LOG_TOUCH:
            print(f"touch {time.time():.2f} {kind} x={gx:.1f} y={gy:.1f} counts=({int(gx * 1024 / W)},"
                  f"{int(gy * 1024 / H)})", flush=True)
        with self.lock:
            if kind == "down":
                wait = self.t_up + self.MIN_GAP - time.time()
                if wait > 0:
                    time.sleep(wait)
                self.goto(gx, gy, resync=self.touches % 25 == 0)
                self.touches += 1
                time.sleep(0.01)
                self.ev(self.EV_KEY, self.BTN_LEFT, 1)
                self.syn()
                self.down = True
                self.t_down = time.time()
            elif kind == "move" and self.down:
                self.goto(gx, gy, resync=False)
            elif kind == "up" and self.down:
                self.goto(gx, gy, resync=False)
                wait = self.t_down + self.MIN_HOLD - time.time()
                if wait > 0:
                    time.sleep(wait)
                self.ev(self.EV_KEY, self.BTN_LEFT, 0)
                self.syn()
                self.down = False
                self.t_up = time.time()

    def key(self, name):
        code = self.KEYS.get(name)
        if code is None:
            return
        with self.lock:
            self.ev(self.EV_KEY, code, 1)
            self.syn()
            time.sleep(0.15)
            self.ev(self.EV_KEY, code, 0)
            self.syn()


# ---------------------------------------------------------------- web

cap = Capture()
inp = Input()
core = Core()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path, _, query = self.path.partition("?")
        if path in ("/", "/index.html"):
            self.send(200, open(os.path.join(HERE, "index.html"), "rb").read(), "text/html; charset=utf-8")
        elif path == "/manifest.json":
            self.send(200, json.dumps({"name": "Megatouch", "short_name": "Megatouch", "display": "fullscreen",
                                       "orientation": "landscape", "background_color": "#000000",
                                       "start_url": "/"}).encode(), "application/manifest+json")
        elif path in ("/frame", "/audio") and core.state() != "on":
            self.send(503, json.dumps({"state": core.state()}).encode(), "application/json")
        elif path == "/audio":
            after = 0
            for kv in query.split("&"):
                if kv.startswith("after="):
                    after = int(kv[6:] or 0)
            self.send(200, core.audio(after), "application/octet-stream")
        elif path == "/frame":
            after = 0
            for kv in query.split("&"):
                if kv.startswith("after="):
                    after = int(kv[6:] or 0)
            cap.last_client = time.time()
            with cap.cond:
                cap.cond.wait_for(lambda: cap.seq != after, timeout=2.0)
            self.send(200, cap.packet(after), "application/octet-stream")
        else:
            self.send(404, b"not found", "text/plain")

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        try:
            msg = json.loads(self.rfile.read(n) or b"{}")
        except ValueError:
            msg = {}
        if core.state() != "on":
            pass
        elif self.path == "/touch":
            for e in msg.get("events", []):
                inp.touch(e.get("t"), float(e.get("x", 0)), float(e.get("y", 0)))
        elif self.path == "/key":
            inp.key(msg.get("k"))
        self.send(204, b"", "text/plain")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    port = int(args[0]) if args else 8080
    threading.Thread(target=cap.run, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    srv.daemon_threads = True
    print(f"megatouch remote on port {port}", flush=True)
    srv.serve_forever()


if __name__ == "__main__":
    main()
