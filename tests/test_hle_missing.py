"""tools/hle_missing.py: which imports have no HLE implementation."""
import importlib.util
import unittest
from pathlib import Path


spec = importlib.util.spec_from_file_location(
    "hle_missing", Path(__file__).resolve().parents[1] / "tools/hle_missing.py"
)
hle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hle)

SRC = """
HLE("kernel32.dll", CreateFileA, 1)
HLE32("user32.dll", MessageBoxA, 2)
HLE_NAMED("ws2_32.dll", "WSACleanup", 3)
HLE_NAMED64("kernel32.dll", "ExitProcess", 4)
RECOMP_WS2(116, WSAStartup)
static Registrar w_BitBlt{"gdi32.dll", "BitBlt", 1, &BitBlt};
"""


class ImplementedTests(unittest.TestCase):
    def test_all_the_forms(self):
        self.assertEqual(hle.implemented(SRC), {
            ("kernel32.dll", "CreateFileA"),
            ("user32.dll", "MessageBoxA"),
            ("ws2_32.dll", "WSACleanup"),
            ("kernel32.dll", "ExitProcess"),
            ("ws2_32.dll", "WSAStartup"),
            ("ws2_32.dll", "#116"),
            ("gdi32.dll", "BitBlt"),
        })


class MissingTests(unittest.TestCase):
    def test_missing_by_dll_case_insensitively(self):
        have = hle.implemented(SRC)
        rows = [
            ["m", "KERNEL32.DLL", "CreateFileA"],   # implemented (dll case-folded)
            ["m", "kernel32.dll", "ReadFile"],      # missing
            ["m", "ws2_32.dll", "WSAStartup"],      # implemented
            ["m", "ws2_32.dll", "#116"],            # implemented by ordinal
            ["m", "ws2_32.dll", "send"],            # missing
        ]
        self.assertEqual(hle.missing(rows, have), {
            "kernel32.dll": {"ReadFile"},
            "ws2_32.dll": {"send"},
        })


if __name__ == "__main__":
    unittest.main()
