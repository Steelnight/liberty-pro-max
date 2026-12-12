"""tools/findpat.py: pattern parsing and matching in a minimal PE."""
import importlib.util
import io
import struct
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    "findpat", Path(__file__).resolve().parents[1] / "tools/findpat.py"
)
findpat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(findpat)


def make_pe(code, raw=0x200):
    data = bytearray(raw + len(code))
    struct.pack_into("<I", data, 0x3C, 0x80)
    pe = 0x80
    struct.pack_into("<H", data, pe + 6, 1)    # one section
    struct.pack_into("<H", data, pe + 20, 0)   # no optional header: sections follow
    struct.pack_into("<I", data, pe + 24 + 28, 0x400000)
    off = pe + 24
    data[off:off + 8] = b".text\x00\x00\x00"
    struct.pack_into("<IIII", data, off + 8, len(code), 0x1000, len(code), raw)
    struct.pack_into("<I", data, off + 36, 0x20000000)  # executable
    data[raw:raw + len(code)] = code
    return bytes(data)


class FindTests(unittest.TestCase):
    def test_exact_and_wildcard(self):
        data = make_pe(b"\x00\xde\xad\xbe\xef")
        self.assertEqual(findpat.find(data, "DE AD"), [0x401001])
        self.assertEqual(findpat.find(data, "DE ?? ?? EF"), [0x401001])
        self.assertEqual(findpat.find(data, "BE EF"), [0x401003])

    def test_overlapping_hits(self):
        data = make_pe(b"\xaa\xaa\xaa")
        self.assertEqual(findpat.find(data, "AA AA"), [0x401000, 0x401001])

    def test_wildcard_only_matches_everywhere(self):
        data = make_pe(b"\x01\x02\x03\x04")
        self.assertEqual(findpat.find(data, "?? ??"), [0x401000, 0x401001, 0x401002])

    def test_bad_patterns_raise_value_error(self):
        data = make_pe(b"\x00")
        for pat in ("", "ZZ", "1FF", "?F"):
            with self.assertRaises(ValueError, msg=pat):
                findpat.find(data, pat)

    def test_main_exit_status_and_all_hits(self):
        with tempfile.TemporaryDirectory() as d:
            exe = Path(d) / "x.exe"
            exe.write_bytes(make_pe(b"\xaa" * 10))
            out, err = io.StringIO(), io.StringIO()
            with patch.object(findpat.sys, "argv", ["findpat.py", str(exe), "AA", ""]), \
                 redirect_stdout(out), redirect_stderr(err):
                self.assertEqual(findpat.main(), 2)
            first = out.getvalue().splitlines()[0]
            self.assertIn("10 match(es)", first)
            self.assertEqual(len(first.split(": ")[-1].split()), 10)  # not truncated to 8
            self.assertIn("empty pattern", err.getvalue())


if __name__ == "__main__":
    unittest.main()
