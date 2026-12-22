# Skriver Island/DuetBlink.ttf: jämna siffror är en fylld ruta, udda är tomma, allt annat saknar bredd.
# En tidräknare i det här typsnittet blinkar en gång i sekunden av sig själv, även i Dynamic Island.
import os, struct
def u16(*v): return struct.pack('>%dH' % len(v), *[x & 0xffff for x in v])
def u32(*v): return struct.pack('>%dI' % len(v), *[x & 0xffffffff for x in v])
NAME = 'DuetBlink'; UP, DOWN, EM = 800, -200, 1000
box = [(0, DOWN), (0, UP), (EM, UP), (EM, DOWN)]
glyph = u16(1, 0, DOWN, EM, UP) + u16(3) + u16(0) + bytes([1] * 4)
xs = ys = b''; px = py = 0
for x, y in box:
    xs += u16(x - px); ys += u16(y - py); px, py = x, y
glyph += xs + ys
glyph += b'\0' * (-len(glyph) % 4)
glyphs = [b'', glyph, b'', b'']            # 0 saknas, 1 fylld, 2 tom, 3 utan bredd
widths = [0, EM, EM, 0]
chars = {ord(str(d)): 1 if d % 2 == 0 else 2 for d in range(10)}
for c in (0x20, 0x2c, 0x2d, 0x2e, 0x3a, 0xa0, 0x2009, 0x200e, 0x200f, 0x202f, 0x2212, 0x2236): chars[c] = 3
codes = sorted(chars)
n = len(codes) + 1; s = 1; e = 0
while s * 2 <= n: s *= 2; e += 1
sub = u16(4, 16 + 8 * n, 0, n * 2, s * 2, e, (n - s) * 2) + u16(*codes, 0xffff) + u16(0) + u16(*codes, 0xffff) + u16(*[chars[c] - c for c in codes], 1) + u16(*[0] * n)
cmap = u16(0, 2, 0, 3) + u32(20) + u16(3, 1) + u32(20) + sub
texts = {1: NAME, 2: 'Regular', 3: NAME + ' 1', 4: NAME, 5: 'Version 1.0', 6: NAME}
rows = b''; data = b''
for k, v in texts.items():
    raw = v.encode('utf-16-be'); rows += u16(3, 1, 0x409, k, len(raw), len(data)); data += raw
off = [0]
for g in glyphs: off.append(off[-1] + len(g))
tables = {
    b'OS/2': u16(4, 500, 400, 5, 0, 650, 700, 0, 140, 650, 700, 0, 480, 50, 250, 0) + bytes(10) + u32(1, 0, 0, 0) + b'NONE' + u16(0x40, codes[0], codes[-1], UP, DOWN, 0, UP, -DOWN) + u32(1, 0) + u16(500, 700, 0, 32, 1),
    b'cmap': cmap, b'glyf': b''.join(glyphs),
    b'head': u32(0x10000, 0x10000, 0, 0x5f0f3cf5) + u16(3, EM) + struct.pack('>qq', 3849984000, 3849984000) + u16(0, DOWN, EM, UP, 0, 8, 2, 1, 0),
    b'hhea': u32(0x10000) + u16(UP, DOWN, 0, EM, 0, 0, EM, 1, 0, 0, 0, 0, 0, 0, 0, len(glyphs)),
    b'hmtx': b''.join(u16(w, 0) for w in widths), b'loca': u32(*off),
    b'maxp': u32(0x10000) + u16(len(glyphs), 4, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0),
    b'name': u16(0, len(texts), 6 + 12 * len(texts)) + rows + data,
    b'post': u32(0x30000, 0) + u16(-75, 50) + u32(1, 0, 0, 0, 0)}
def total(b): b += b'\0' * (-len(b) % 4); return sum(struct.unpack('>%dI' % (len(b) // 4), b)) & 0xffffffff
def build(t):
    head = u32(0x10000) + u16(len(t), 128, 3, len(t) * 16 - 128); pos = 12 + 16 * len(t); body = b''
    for tag in sorted(t):
        head += tag + u32(total(t[tag]), pos + len(body), len(t[tag])); body += t[tag] + b'\0' * (-len(t[tag]) % 4)
    return head + body
fix = (0xb1b0afba - total(build(tables))) & 0xffffffff
h = tables[b'head']; tables[b'head'] = h[:8] + u32(fix) + h[12:]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'Island', NAME + '.ttf')
open(out, 'wb').write(build(tables)); print(len(build(tables)), 'byte')
