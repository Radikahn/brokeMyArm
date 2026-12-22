"""The little PNG handling the harness needs, so it only uses the standard library.

Reads and writes 8-bit RGB pictures with unfiltered rows, which is what
tests/harness/hook.c produces.
"""
import struct
import zlib

SIGNATURE = b"\x89PNG\r\n\x1a\n"
MAX_SIDE = 16384


class Picture:
    def __init__(self, width, height, rows):
        self.width, self.height = width, height
        self._rows = rows  # every row is a zero filter byte, then RGB

    def pixel(self, x, y):
        at = y * (self.width * 3 + 1) + 1 + x * 3
        return tuple(self._rows[at : at + 3])

    def summary(self):
        """How much of the picture is black, and roughly how many colours it has."""
        step = max(1, self.width * self.height // 20000) | 1
        sample = [
            self.pixel(i % self.width, i // self.width)
            for i in range(0, self.width * self.height, step)
        ]
        black = sum(1 for p in sample if max(p) < 8)
        return {"black_fraction": round(black / len(sample), 3), "colours": len(set(sample))}


def decode(data):
    """The data comes from a program we don't trust, so check it as we go."""
    if data[:8] != SIGNATURE:
        raise ValueError("not a PNG")
    at, header, compressed = 8, None, []
    while at + 12 <= len(data):
        length, kind = struct.unpack_from(">I4s", data, at)
        body = data[at + 8 : at + 8 + length]
        if len(body) != length:
            raise ValueError("truncated PNG")
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            compressed.append(body)
        at += 12 + length
    if not header:
        raise ValueError("no header")
    width, height = header[:2]
    if header[2:] != (8, 2, 0, 0, 0) or not 0 < width <= MAX_SIDE or not 0 < height <= MAX_SIDE:
        raise ValueError("unsupported PNG")
    size = (width * 3 + 1) * height
    stream = zlib.decompressobj()
    rows = stream.decompress(b"".join(compressed), size)
    if len(rows) != size or any(rows[:: width * 3 + 1]):
        raise ValueError("unsupported or short picture data")
    return Picture(width, height, rows)


def read(path):
    with open(path, "rb") as f:
        return decode(f.read())


def encode(picture):
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", picture.width, picture.height, 8, 2, 0, 0, 0)
    return (
        SIGNATURE
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(picture._rows, 6))
        + chunk(b"IEND", b"")
    )
