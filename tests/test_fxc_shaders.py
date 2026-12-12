"""tools/fxc_shaders.py: rgxa fragments, truncated effects, exit status."""
import importlib.util
import io
import os
import struct
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    "fxc_shaders", Path(__file__).resolve().parents[1] / "tools/fxc_shaders.py"
)
fxc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fxc)


def effect(vs_blob=b"\x01\x02\x03", name=b"pos"):
    variable = bytes([0, 0]) + struct.pack("<H", 0) + bytes([len(name)]) + name
    return (b"rgxa" + bytes([1, 1]) + variable
            + struct.pack("<HH", len(vs_blob), 0) + vs_blob + bytes([0]))


class FragmentsTests(unittest.TestCase):
    def test_valid_effect(self):
        self.assertEqual(fxc.fragments(effect()), [("vs", 0, b"\x01\x02\x03")])

    def test_truncations_are_value_errors(self):
        blob = effect()
        for cut in (4, 5, 6, 8, 12, len(blob) - 2, len(blob) - 1):
            with self.assertRaises(ValueError, msg=f"cut at {cut}"):
                fxc.fragments(blob[:cut])

    def test_not_an_effect(self):
        with self.assertRaises(ValueError):
            fxc.fragments(b"nope" + effect()[4:])


class MainTests(unittest.TestCase):
    def run_main(self, files):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for name, data in files:
                p = Path(d) / name
                p.write_bytes(data)
                paths.append(str(p))
            out = str(Path(d) / "out")
            buf, err = io.StringIO(), io.StringIO()
            with patch.object(fxc.sys, "argv", ["fxc_shaders.py", out] + paths), \
                 redirect_stdout(buf), redirect_stderr(err):
                code = fxc.main()
            written = sorted(str(p.relative_to(out)) for p in Path(out).rglob("*") if p.is_file()) \
                if os.path.isdir(out) else []
            return code, written, err.getvalue()

    def test_all_valid_exits_zero(self):
        code, written, _ = self.run_main([("a.fxc", effect())])
        self.assertEqual(code, 0)
        self.assertEqual(written, ["a/vs0.vso"])

    def test_one_truncated_of_two_exits_one_and_writes_the_other(self):
        code, written, err = self.run_main([("bad.fxc", effect()[:9]), ("good.fxc", effect())])
        self.assertEqual(code, 1)
        self.assertEqual(written, ["good/vs0.vso"])
        self.assertIn("bad.fxc", err)


if __name__ == "__main__":
    unittest.main()
