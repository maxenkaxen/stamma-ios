"""Byter appikonens bilder i en färdig Assets.car, utan Xcode.

Xcode har redan gjort plats för en ljus och en mörk ikon. Här skrivs bara bildernas innehåll om.
    python ikonbyte.py visa Assets.car
    python ikonbyte.py byt Assets.car ljus.png mork.png
"""
import struct
import sys

ROWS = 341
# Apples avkodare slutar efter 768 kB i samma block, så blocken är små.
BLOCK = 1 << 16


# MARK: LZFSE. Läser Apples block och skriver egna i den enklare varianten LZVN.

def _nbits(v):
    return v.bit_length()


def _table(states, freq):
    out = []
    for symbol, f in enumerate(freq):
        if not f:
            continue
        k = _nbits(states) - _nbits(f)
        j0 = ((2 * states) >> k) - f
        for j in range(f):
            out.append((k, symbol, ((f + j) << k) - states) if j < j0 else (k - 1, symbol, (j - j0) << (k - 1)))
    return out


_L = ([0] * 16 + [2, 3, 5, 8], list(range(16)) + [16, 20, 28, 60])
_M = ([0] * 16 + [3, 5, 8, 11], list(range(16)) + [16, 24, 56, 312])
_DX = [n for n in range(16) for _ in range(4)]
_DB = [0]
for _x in _DX[:-1]:
    _DB.append(_DB[-1] + (1 << _x))
_D = (_DX, _DB)
_FREQ_BITS = [2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14] * 2
_FREQ = [0, 2, 1, 4, 0, 3, 1, -1, 0, 2, 1, 5, 0, 3, 1, -1, 0, 2, 1, 6, 0, 3, 1, -1, 0, 2, 1, 7, 0, 3, 1, -1]


class _Back:
    """Bitarna läses bakifrån."""

    def __init__(self, data, unused):
        self.value = int.from_bytes(data, 'little')
        self.at = len(data) * 8 - unused

    def pull(self, n):
        self.at -= n
        return (self.value >> self.at) & ((1 << n) - 1)


def _v2(data, at, out):
    a, b, c = struct.unpack_from('<QQQ', data, at + 8)
    take = lambda v, low, n: (v >> low) & ((1 << n) - 1)
    literals, literal_bytes, matches, literal_unused = take(a, 0, 20), take(a, 20, 20), take(a, 40, 20), 7 - take(a, 60, 3)
    states = [take(b, 10 * i, 10) for i in range(4)]
    lmd_bytes, lmd_unused = take(b, 40, 20), 7 - take(b, 60, 3)
    head, l, m, d = take(c, 0, 32), take(c, 32, 10), take(c, 42, 10), take(c, 52, 10)
    bits, spot, freq = int.from_bytes(data[at + 32:at + head], 'little'), 0, []
    for _ in range(360):
        v = (bits >> spot) & 0x3fff
        n = _FREQ_BITS[v & 31]
        freq.append(8 + ((v >> 4) & 15) if n == 8 else 24 + ((v >> 4) & 0x3ff) if n == 14 else _FREQ[v & 31])
        spot += n
    tl, tm, td, tx = _table(64, freq[:20]), _table(64, freq[20:40]), _table(256, freq[40:104]), _table(1024, freq[104:])
    at += head
    # Hela talet på en gång blir långsamt för stora block, så det läses i bitar om 4 kB.
    reader = _Chunked(data[at:at + literal_bytes], literal_unused)
    text = bytearray()
    for i in range(literals):
        k, symbol, delta = tx[states[i & 3]]
        states[i & 3] = delta + reader.pull(k)
        text.append(symbol)
    at += literal_bytes
    reader = _Chunked(data[at:at + lmd_bytes], lmd_unused)
    used, far = 0, 0
    for _ in range(matches):
        values = []
        for table, state, (extra, base) in ((tl, l, _L), (tm, m, _M), (td, d, _D)):
            k, symbol, delta = table[state]
            got = reader.pull(k + extra[symbol])
            values.append((delta + (got >> extra[symbol]), base[symbol] + (got & ((1 << extra[symbol]) - 1))))
        (l, run), (m, copy), (d, new) = values
        far = new or far
        out += text[used:used + run]
        used += run
        if copy:
            start = len(out) - far
            piece = bytes(out[start:start + min(far, copy)])
            out += (piece * (copy // len(piece) + 1))[:copy]
    return at + lmd_bytes


class _Chunked:
    def __init__(self, data, unused):
        self.data, self.end, self.value, self.bits = data, len(data), 0, -unused
        self.fill()

    def fill(self):
        start = max(0, self.end - 4096)
        piece = self.data[start:self.end]
        self.value = (self.value << (8 * len(piece))) | int.from_bytes(piece, 'little')
        self.bits += 8 * len(piece)
        self.end = start
        self.value &= (1 << self.bits) - 1

    def pull(self, n):
        if n > self.bits:
            self.fill()
        self.bits -= n
        got = self.value >> self.bits
        self.value &= (1 << self.bits) - 1
        return got


def _lzvn(data, out):
    i, far = 0, 0

    def copy(n):
        start = len(out) - far
        piece = bytes(out[start:start + min(far, n)])
        out.extend((piece * (n // len(piece) + 1))[:n])
    while True:
        op = data[i]
        if op == 6:
            return
        if op in (14, 22):
            i += 1
            continue
        if op >= 0xf0:
            n, i = (16 + data[i + 1], i + 2) if op == 0xf0 else (op & 15, i + 1)
            copy(n)
        elif op >= 0xe0:
            n, i = (16 + data[i + 1], i + 2) if op == 0xe0 else (op & 15, i + 1)
            out += data[i:i + n]
            i += n
        elif 0xa0 <= op < 0xc0:
            word = data[i + 1] | data[i + 2] << 8
            run, n, far = (op >> 3) & 3, ((op & 7) << 2 | word & 3) + 3, word >> 2
            out += data[i + 3:i + 3 + run]
            i += 3 + run
            copy(n)
        else:
            run, n, low = op >> 6, ((op >> 3) & 7) + 3, op & 7
            if low == 7:
                far, i = data[i + 1] | data[i + 2] << 8, i + 3
            elif low == 6:
                i += 1
            else:
                far, i = low << 8 | data[i + 1], i + 2
            out += data[i:i + run]
            i += run
            copy(n)


def unpack(data):
    out, at = bytearray(), 0
    while True:
        magic = data[at:at + 4]
        if magic == b'bvx$':
            return bytes(out)
        if magic == b'bvx2':
            at = _v2(data, at, out)
        elif magic == b'bvxn':
            size = struct.unpack_from('<I', data, at + 8)[0]
            _lzvn(data[at + 12:at + 12 + size], out)
            at += 12 + size
        elif magic == b'bvx-':
            size = struct.unpack_from('<I', data, at + 4)[0]
            out += data[at + 8:at + 8 + size]
            at += 8 + size
        else:
            raise ValueError('okänt block ' + repr(magic))


def pack(data, row, most=BLOCK):
    """En ikon är stora lugna ytor: samma som bildpunkten före eller raden ovanför räcker långt."""
    import numpy as np
    raw = np.frombuffer(data, np.uint8)
    size = len(raw)

    def runs(far):
        same = np.zeros(size, bool)
        same[far:] = raw[far:] == raw[:-far]
        breaks = np.append(np.flatnonzero(~same), size)
        return breaks[np.searchsorted(breaks, np.arange(size))] - np.arange(size)
    near, above = runs(4), runs(row)
    out = bytearray()

    def literals(a, b):
        while a < b:
            n = min(271, b - a)
            out.extend(bytes([0xe0, n - 16]) if n > 15 else bytes([0xe0 | n]))
            out.extend(data[a:a + n])
            a += n
    for begin in range(0, size, most):
        end = min(size, begin + most)
        head, i, start, far = len(out), begin, begin, 0
        out.extend(bytes(12))
        while i < end:
            n, d = max((int(above[i]), row), (int(near[i]), 4))
            n = min(n, end - i)
            if n < 6:
                i += 1
                continue
            literals(start, i)
            first = 0
            if d != far:
                first, far = min(10, n), d
                out.extend(bytes([(first - 3) << 3 | 7, d & 255, d >> 8]))
            left = n - first
            while left:
                m = min(271, left)
                out.extend(bytes([0xf0, m - 16]) if m > 15 else bytes([0xf0 | m]))
                left -= m
            i += n
            start = i
        literals(start, end)
        out.extend(b'\6' + bytes(7))
        struct.pack_into('<4sII', out, head, b'bvxn', end - begin, len(out) - head - 12)
    return bytes(out) + b'bvx$'


# MARK: Filen

class Car:
    def __init__(self, data):
        self.data = bytearray(data)
        magic, _, _, self.index, _, names, _ = struct.unpack_from('>8sIIIIII', data)
        if magic != b'BOMStore':
            raise ValueError('inte en Assets.car')
        count = struct.unpack_from('>I', data, self.index)[0]
        self.blocks = [struct.unpack_from('>II', data, self.index + 4 + 8 * i) for i in range(count)]
        self.names, at = {}, names + 4
        for _ in range(struct.unpack_from('>I', data, names)[0]):
            block, size = struct.unpack_from('>IB', data, at)
            self.names[bytes(data[at + 5:at + 5 + size]).decode()] = block
            at += 5 + size
        form = self.block(self.names['KEYFORMAT'])
        self.key = struct.unpack_from('<%dI' % struct.unpack_from('<I', form, 8)[0], form, 12)
        self.looks = {bytes(self.block(v))[:2]: bytes(self.block(k)).decode() for k, v in self.tree('APPEARANCEKEYS')} if 'APPEARANCEKEYS' in self.names else {}

    def block(self, i):
        at, size = self.blocks[i]
        return self.data[at:at + size]

    def tree(self, name):
        def walk(i):
            node = self.block(i)
            leaf, count = struct.unpack_from('>HH', node)
            pairs = [struct.unpack_from('>II', node, 12 + 8 * n) for n in range(count)]
            if leaf:
                return [(k, v) for v, k in pairs]
            below = [v for v, _ in pairs] + [struct.unpack_from('>I', node, 12 + 8 * count)[0]]
            return [x for v in below if v for x in walk(v)]
        return walk(struct.unpack_from('>I', self.block(self.names[name]), 8)[0])

    def pictures(self):
        """Ikonens stora bilder: (blockets nummer, utseende, namn, bredd, höjd, bildens början i blocket)."""
        for k, v in self.tree('RENDITIONS'):
            key = dict(zip(self.key, struct.unpack('<%dH' % len(self.key), self.block(k))))
            block = self.block(v)
            wide, high = struct.unpack_from('<II', block, 12)
            tlv = struct.unpack_from('<I', block, 168)[0]
            name = bytes(block[40:168]).split(b'\0')[0].decode()
            if bytes(block[24:28]) == b'BGRA' and wide == high == 1024 and bytes(block[184 + tlv:188 + tlv]) == b'MLEC':
                yield v, self.looks.get(struct.pack('<H', key.get(7, 0)), str(key.get(7, 0))), name, wide, high, 184 + tlv

    def pixels(self, i, at):
        block, out = self.block(i), bytearray()
        version, kind, count = struct.unpack_from('<III', block, at + 4)
        if kind != 4:
            raise ValueError('bilden är packad på ett annat sätt: %d' % kind)
        at += 16
        for _ in range(count):
            size = struct.unpack_from('<I', block, at + 16)[0]
            out += unpack(bytes(block[at + 20:at + 20 + size]))
            at += 20 + size
        return bytes(out)

    def put(self, i, at, pixels, wide, high):
        row, parts = wide * 4, []
        for top in range(0, high, ROWS):
            rows = min(ROWS, high - top)
            packed = pack(pixels[top * row:(top + rows) * row], row)
            parts.append(b'KCBC' + struct.pack('<IIII', 0, 0, rows, len(packed)) + packed)
        old = self.block(i)
        picture = bytes(old[at:at + 12]) + struct.pack('<I', len(parts)) + b''.join(parts)
        new = bytearray(old[:at]) + picture
        struct.pack_into('<I', new, 180, len(picture))
        # Det nya blocket läggs sist, och det gamla nollas så att bilden inte ligger kvar.
        spot, size = self.blocks[i]
        self.data[spot:spot + size] = bytes(size)
        self.data += bytes(-len(self.data) % 16)
        self.blocks[i] = (len(self.data), len(new))
        struct.pack_into('>II', self.data, self.index + 4 + 8 * i, *self.blocks[i])
        self.data += new


def swap(data, light, dark):
    """Ny Assets.car med bilderna `light` och `dark` (PIL, 1024 px). Kastar fel om någon av platserna saknas."""
    car, left = Car(data), {'ljus', 'mork'}
    for block, look, _, wide, high, at in list(car.pictures()):
        side = 'mork' if 'Dark' in look else 'ljus' if 'Tint' not in look else None
        if side is None:
            continue
        picture = (dark if side == 'mork' else light).convert('RGBA').resize((wide, high))
        car.put(block, at, picture.tobytes('raw', 'BGRA'), wide, high)
        left.discard(side)
    if left:
        raise ValueError('plats saknas för: ' + ', '.join(sorted(left)))
    return bytes(car.data)


if __name__ == '__main__':
    from PIL import Image
    what, path = sys.argv[1:3]
    if what == 'byt':
        result = swap(open(path, 'rb').read(), Image.open(sys.argv[3]), Image.open(sys.argv[4]))
        open(path, 'wb').write(result)
    car = Car(open(path, 'rb').read())
    for block, look, name, wide, high, at in car.pictures():
        pixels = car.pixels(block, at)
        spots = [(x, y) for x, y in ((20, 20), (512, 300), (512, 512))]
        print(look, name, wide, high, len(pixels) == wide * high * 4, [tuple(pixels[(y * wide + x) * 4:(y * wide + x) * 4 + 4]) for x, y in spots])
