#!/usr/bin/env python3
"""Find byte patterns in a PE's code: virtual addresses of each match.

    findpat.py GTAIV.exe "F3 0F 2C 44 24 04 ? ? 91" ["..."]

`?` (or `??`) matches any byte. Searches the executable sections only.
"""
import struct
import sys
from array import array


def sections(data):
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    nsec = struct.unpack_from("<H", data, pe + 6)[0]
    opt = struct.unpack_from("<H", data, pe + 20)[0]
    base = struct.unpack_from("<I", data, pe + 24 + 28)[0]
    off = pe + 24 + opt
    for i in range(nsec):
        name, vsize, va, rsize, raw = struct.unpack_from("<8sIIII", data, off + 40 * i)
        chars = struct.unpack_from("<I", data, off + 40 * i + 36)[0]
        if chars & 0x20000000:  # IMAGE_SCN_MEM_EXECUTE
            yield base + va, data[raw:raw + min(vsize, rsize)]


def parse_pattern(pattern):
    toks = pattern.split()
    if not toks:
        raise ValueError("empty pattern")
    want = []
    for t in toks:
        if t.strip("?") == "":
            want.append(None)
            continue
        try:
            b = int(t, 16)
        except ValueError:
            raise ValueError(f"bad pattern byte {t!r} (want hex or ?)") from None
        if not 0 <= b <= 0xFF:
            raise ValueError(f"pattern byte {t!r} is not a byte")
        want.append(b)
    return want


def iter_hits(data, want):
    """Yield match addresses: streaming, so a wildcard-only pattern over a
    large section does not materialise every offset as a list."""
    for va, code in sections(data):
        if len(want) > len(code):
            continue
        first = next((i for i, b in enumerate(want) if b is not None), None)
        if first is None:  # wildcards only: every offset matches
            yield from (va + j for j in range(len(code) - len(want) + 1))
            continue
        start = 0
        while True:
            i = code.find(bytes([want[first]]), start)
            if i < 0:
                break
            j = i - first
            if j >= 0 and j + len(want) <= len(code) and all(
                    w is None or code[j + k] == w for k, w in enumerate(want)):
                yield va + j
            start = i + 1


def find(data, pattern):
    return list(iter_hits(data, parse_pattern(pattern)))


def main():
    data = open(sys.argv[1], "rb").read()
    status = 0
    for p in sys.argv[2:]:
        try:
            want = parse_pattern(p)
        except ValueError as e:
            print(f"{p}: {e}", file=sys.stderr)
            status = 2
            continue
        hits = array("I", iter_hits(data, want))
        sys.stdout.write(f"{p}: {len(hits)} match(es):")
        chunk = []
        for h in hits:
            chunk.append(f"{h:08X}")
            if len(chunk) >= 1024:
                sys.stdout.write(" " + " ".join(chunk))
                chunk = []
        if chunk:
            sys.stdout.write(" " + " ".join(chunk))
        sys.stdout.write("\n")
    return status


if __name__ == "__main__":
    sys.exit(main())
