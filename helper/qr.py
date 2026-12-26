"""A small QR code maker (byte mode, error correction L, versions 1 to 10), so the setup needs no downloads."""
ECC = (0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18)        # error correction codewords per block, by version
BLOCKS = (0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4)


def _raw_bits(v):
    n = (16 * v + 128) * v + 64
    if v >= 2:
        a = v // 7 + 2
        n -= (25 * a - 10) * a - 55
        if v >= 7: n -= 36
    return n


def _mul(x, y):
    z = 0
    for i in range(7, -1, -1):
        z = (z << 1) ^ ((z >> 7) * 0x11D)
        z ^= ((y >> i) & 1) * x
    return z


def _divisor(degree):
    r, root = [0] * (degree - 1) + [1], 1
    for _ in range(degree):
        for j in range(degree):
            r[j] = _mul(r[j], root) ^ (r[j + 1] if j + 1 < degree else 0)
        root = _mul(root, 2)
    return r


def _remainder(data, div):
    r = [0] * len(div)
    for b in data:
        f = b ^ r.pop(0)
        r.append(0)
        r = [x ^ _mul(d, f) for x, d in zip(r, div)]
    return r


def _codewords(data):
    for v in range(1, 11):
        room = _raw_bits(v) // 8 - ECC[v] * BLOCKS[v]
        count = 8 if v < 10 else 16
        if 4 + count + 8 * len(data) <= room * 8: break
    else: raise ValueError("too long for this QR code maker")
    bits = "0100" + format(len(data), f"0{count}b") + "".join(format(b, "08b") for b in data)
    bits += "0" * min(4, room * 8 - len(bits))
    bits += "0" * (-len(bits) % 8)
    out = [int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)]
    while len(out) < room: out += [0xEC, 0x11][:room - len(out)]
    # split into blocks, add error correction, interleave
    raw, n = _raw_bits(v) // 8, BLOCKS[v]
    short, first_long, div, parts, k = raw // n, n - raw % n, _divisor(ECC[v]), [], 0
    for i in range(n):
        size = short - ECC[v] + (i >= first_long)
        d = out[k:k + size]; k += size
        parts.append((d, _remainder(d, div)))
    longest = max(len(d) for d, _ in parts)
    result = [d[i] for i in range(longest) for d, _ in parts if i < len(d)]
    return v, result + [e[i] for i in range(ECC[v]) for _, e in parts]


MASKS = (lambda x, y: (x + y) % 2, lambda x, y: y % 2, lambda x, y: x % 3, lambda x, y: (x + y) % 3,
         lambda x, y: (x // 3 + y // 2) % 2, lambda x, y: x * y % 2 + x * y % 3,
         lambda x, y: (x * y % 2 + x * y % 3) % 2, lambda x, y: ((x + y) % 2 + x * y % 3) % 2)


def matrix(text):
    """Rows of booleans, True for dark, without the quiet zone."""
    v, words = _codewords(text.encode())
    size = v * 4 + 17
    m, fixed = [[False] * size for _ in range(size)], [[False] * size for _ in range(size)]

    def put(x, y, dark): m[y][x], fixed[y][x] = bool(dark), True

    for i in range(size): put(6, i, i % 2 == 0); put(i, 6, i % 2 == 0)
    for cx, cy in ((3, 3), (size - 4, 3), (3, size - 4)):
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                if 0 <= cx + dx < size and 0 <= cy + dy < size: put(cx + dx, cy + dy, max(abs(dx), abs(dy)) not in (2, 4))
    if v > 1:
        a = v // 7 + 2
        step = (v * 8 + a * 3 + 5) // (a * 4 - 4) * 2
        pos = [6] + sorted(size - 7 - i * step for i in range(a - 1))
        for i, cx in enumerate(pos):
            for j, cy in enumerate(pos):
                if (i, j) in ((0, 0), (0, a - 1), (a - 1, 0)): continue
                for dy in range(-2, 3):
                    for dx in range(-2, 3): put(cx + dx, cy + dy, max(abs(dx), abs(dy)) != 1)
    if v >= 7:
        r = v
        for _ in range(12): r = (r << 1) ^ ((r >> 11) * 0x1F25)
        for i in range(18):
            a, b = size - 11 + i % 3, i // 3
            put(a, b, (v << 12 | r) >> i & 1); put(b, a, (v << 12 | r) >> i & 1)

    def format_bits(mask):
        d = r = 1 << 3 | mask                   # 1: level L
        for _ in range(10): r = (r << 1) ^ ((r >> 9) * 0x537)
        f = (d << 10 | r) ^ 0x5412
        bit = lambda i: f >> i & 1
        for i in range(6): put(8, i, bit(i))
        put(8, 7, bit(6)); put(8, 8, bit(7)); put(7, 8, bit(8))
        for i in range(9, 15): put(14 - i, 8, bit(i))
        for i in range(8): put(size - 1 - i, 8, bit(i))
        for i in range(8, 15): put(8, size - 15 + i, bit(i))
        put(8, size - 8, 1)

    format_bits(0)
    i, right = 0, size - 1
    while right >= 1:
        if right == 6: right = 5
        for vert in range(size):
            for x in (right, right - 1):
                y = size - 1 - vert if (right + 1) & 2 == 0 else vert
                if not fixed[y][x] and i < len(words) * 8:
                    m[y][x] = bool(words[i >> 3] >> (7 - (i & 7)) & 1); i += 1
        right -= 2

    def flip(mask):
        for y in range(size):
            for x in range(size):
                if not fixed[y][x] and MASKS[mask](x, y) == 0: m[y][x] = not m[y][x]

    def penalty():
        n = 0
        for lines in (m, list(zip(*m))):
            for line in lines:
                s = "".join("1" if c else "0" for c in line)
                run = 1
                for a, b in zip(s, s[1:] + "x"):
                    if a == b: run += 1
                    else: n += run - 2 if run >= 5 else 0; run = 1
                n += 40 * (s.count("10111010000") + s.count("00001011101"))
        n += 3 * sum(m[y][x] == m[y][x + 1] == m[y + 1][x] == m[y + 1][x + 1] for y in range(size - 1) for x in range(size - 1))
        return n + abs(sum(map(sum, m)) * 20 - size * size * 10) // (size * size) * 10

    scores = []
    for k in range(8):
        flip(k); format_bits(k); scores.append(penalty()); flip(k)
    best = scores.index(min(scores))
    flip(best); format_bits(best)
    return m


def terminal(text):
    """The code as text, two rows per line, dark on white whatever the terminal's colors are."""
    m = matrix(text)
    w = len(m) + 4
    rows = [[False] * w] * 2 + [[False] * 2 + r + [False] * 2 for r in m] + [[False] * w] * 2
    if len(rows) % 2: rows.append([False] * w)
    color = lambda c, dark: f"\033[{c}8;5;{16 if dark else 231}m"
    return "\n".join("".join(color(3, a) + color(4, b) + "▀" for a, b in zip(t, u)) + "\033[0m" for t, u in zip(rows[::2], rows[1::2]))
