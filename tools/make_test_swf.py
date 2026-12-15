#!/usr/bin/env python3
"""Write a small animated SWF for the smoke test: one shape moving over 24 frames.

usage: make_test_swf.py OUT.swf
"""
import struct
import sys


class Bits:
    def __init__(self):
        self.out, self.acc, self.n = bytearray(), 0, 0

    def u(self, v, n):
        for i in range(n - 1, -1, -1):
            self.acc = (self.acc << 1) | ((v >> i) & 1)
            self.n += 1
            if self.n == 8:
                self.out.append(self.acc)
                self.acc, self.n = 0, 0

    def s(self, v, n):
        self.u(v & ((1 << n) - 1), n)

    def bytes(self):
        if self.n:
            self.u(0, 8 - self.n)
        return bytes(self.out)


def nbits(*vals):
    """bits for signed values"""
    return max(max(abs(v) for v in vals).bit_length() + 1, 1)


def rect(xmin, xmax, ymin, ymax):
    b = Bits()
    n = nbits(xmin, xmax, ymin, ymax)
    b.u(n, 5)
    for v in (xmin, xmax, ymin, ymax):
        b.s(v, n)
    return b.bytes()


def matrix(tx, ty):
    b = Bits()
    b.u(0, 1)       # no scale
    b.u(0, 1)       # no rotate
    n = nbits(tx, ty)
    b.u(n, 5)
    b.s(tx, n)
    b.s(ty, n)
    return b.bytes()


def tag(code, body):
    if len(body) < 63:
        return struct.pack('<H', (code << 6) | len(body)) + body
    return struct.pack('<HI', (code << 6) | 0x3f, len(body)) + body


def define_shape(shape_id, size):
    """DefineShape: a filled square of `size` twips"""
    body = struct.pack('<H', shape_id) + rect(0, size, 0, size)
    body += bytes([1, 0x00, 0xd7, 0x26, 0x2e])   # one solid fill, RGB
    body += bytes([0])                           # no line styles
    b = Bits()
    b.u(1, 4)                                    # NumFillBits
    b.u(0, 4)                                    # NumLineBits
    # style change: move to (0,0), fill style 1
    b.u(0, 1); b.u(0, 1); b.u(0, 1); b.u(1, 1); b.u(0, 1); b.u(1, 1)
    b.u(1, 5); b.s(0, 1); b.s(0, 1)
    b.u(1, 1)
    n = nbits(size)
    for dx, dy in ((size, 0), (0, size), (-size, 0), (0, -size)):
        b.u(1, 1); b.u(1, 1)                     # edge, straight
        b.u(n - 2, 4)
        b.u(0, 1)                                # not a general line
        if dx:
            b.u(0, 1); b.s(dx, n)                # horizontal
        else:
            b.u(1, 1); b.s(dy, n)                # vertical
    b.u(0, 6)                                    # end of shape
    return tag(2, body + b.bytes())


def main():
    frames, w, h, size = 24, 400 * 20, 300 * 20, 80 * 20
    tags = tag(9, bytes([0xff, 0xff, 0xff]))     # SetBackgroundColor
    tags += define_shape(1, size)
    for f in range(frames):
        x, y = 20 * (20 + f * 12), 20 * (40 + (f % 12) * 15)
        flags = 0x02 | 0x04 if f == 0 else 0x01 | 0x04  # place / move, with matrix
        body = bytes([flags]) + struct.pack('<H', 1)
        if f == 0:
            body += struct.pack('<H', 1)
        tags += tag(26, body + matrix(x, y))     # PlaceObject2
        tags += tag(1, b'')                      # ShowFrame
    tags += tag(0, b'')                          # End
    head = rect(0, w, 0, h) + struct.pack('<HH', 24 << 8, frames)
    data = b'FWS' + bytes([10]) + struct.pack('<I', 8 + len(head) + len(tags)) + head + tags
    open(sys.argv[1], 'wb').write(data)


if __name__ == '__main__':
    main()
