"""tools/x86n.py: the lifter's output for small synthetic functions.

x86n.py runs at import and disassembles GTAIV_EXE with llvm-objdump, so
it cannot be imported here. Instead a fake objdump (OBJDUMP env) prints a
canned listing and the lifter runs as a subprocess on it: no game files
needed. The cases pin the flag modelling around lahf (TOOLS-07) and adc
after a narrow add (TOOLS-03), partial-width frame loads and the SSE
memory paths that bypassed the guest fallback (TOOLS-01), ebp copying in
local mode (TOOLS-02), esp arithmetic clearing flags (TOOLS-04), a failed
callee-float probe (TOOLS-05), restoring a saved control word (TOOLS-08)
and the jae bound in complete_jumptables.py (TOOLS-14).
"""
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
X86N = ROOT / "tools" / "x86n.py"

FAKE_OBJDUMP = (
    "#!/usr/bin/env python3\n"
    "import os,sys\n"
    "assert any(a.startswith('--start-address=') for a in sys.argv), sys.argv\n"
    "sys.stdout.write(open(os.environ['X86N_FAKE_LISTING']).read())\n"
)


def run_lift(listing):
    with tempfile.TemporaryDirectory() as d:
        fake = Path(d) / "fake-objdump"
        fake.write_text(FAKE_OBJDUMP)
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        listfile = Path(d) / "listing.txt"
        listfile.write_text(listing)
        env = dict(os.environ, OBJDUMP=str(fake), X86N_FAKE_LISTING=str(listfile),
                   GTAIV_EXE="/nonexistent/GTAIV.exe")
        return subprocess.run([sys.executable, str(X86N), "401000", "401020", "TestFn"],
                              capture_output=True, text=True, env=env, cwd=ROOT)


def lift(listing):
    r = run_lift(listing)
    if r.returncode != 0:
        raise AssertionError(f"x86n failed: {r.stderr.strip()}")
    return r.stdout


LAHF = """\
TestFn:
  401000: ucomiss xmm0, dword ptr [0x500000] <TestFn>
  401007: lahf
  401008: test ah, 0x44
  40100b: jp 0x40100e
  40100d: ret
  40100e: ret
"""

NARROW_ADD_ADC = """\
  401000: mov al, byte ptr [0x500000]
  401007: add al, cl
  401009: adc al, bl
  40100b: ret
"""

WIDE_ADD_ADC = """\
  401000: add eax, ecx
  401002: adc eax, ebx
  401004: ret
"""

CMP_ADC = """\
  401000: cmp eax, ecx
  401002: adc eax, ebx
  401004: ret
"""

WORD_ADD_ADC = """\
  401000: mov ax, word ptr [0x500000]
  401007: add ax, cx
  401009: adc ax, bx
  40100b: ret
"""

NARROW_CMP_ADC = """\
  401000: cmp al, cl
  401002: adc al, bl
  401004: ret
"""

NEG_ADC = """\
  401000: neg eax
  401002: adc eax, ebx
  401004: ret
"""

NARROW_ADD_SBB = """\
  401000: mov al, byte ptr [0x500000]
  401007: add al, cl
  401009: sbb al, bl
  40100b: ret
"""

MERGE_SAME_WIDTH = """\
  401000: test al, al
  401002: je 0x40100a
  401004: add al, cl
  401006: jmp 0x40100c
  40100a: add al, dl
  40100c: adc al, bl
  40100e: ret
"""

MERGE_MIXED_WIDTH = """\
  401000: test al, al
  401002: je 0x40100a
  401004: add al, cl
  401006: jmp 0x40100e
  40100a: add eax, edx
  40100e: adc al, bl
  401010: ret
"""


class LahfTest(unittest.TestCase):
    def test_less_byte(self):
        # ucomiss clears SF/OF/AF (Intel SDM): fa < fb is ZF=PF=0, CF=1,
        # the fixed bit 1 -> 0x03. (The review's TOOLS-07 claimed 0x83;
        # that is wrong and was reverted.)
        out = lift(LAHF)
        self.assertIn("fa < fb ? 0x03u : 0x02u", out)
        # The lahf; test ah,0x44; jp idiom is emitted from fa/fb directly.
        self.assertIn("!(fa == fb)", out)


class AdcCarryTest(unittest.TestCase):
    def test_narrow_add_carry_uses_operand_width(self):
        # The carry out of an 8-bit add is bit 8 of cu+cv, not the stale
        # 32-bit cl/cr from an earlier compare.
        out = lift(NARROW_ADD_ADC)
        self.assertIn("cu = ", out)
        self.assertIn("((cu + cv) >> 8)", out)
        self.assertNotIn("(cl + cr < cl)", out)

    def test_wide_add_carry_unchanged(self):
        out = lift(WIDE_ADD_ADC)
        self.assertIn("(cl + cr < cl)", out)

    def test_cmp_carry_unchanged(self):
        out = lift(CMP_ADC)
        self.assertIn("(cu < cv)", out)

    def test_word_add_carry(self):
        out = lift(WORD_ADD_ADC)
        self.assertIn("((cu + cv) >> 16)", out)

    def test_narrow_cmp_carry(self):
        out = lift(NARROW_CMP_ADC)
        self.assertIn("(cu < cv)", out)

    def test_neg_carry(self):
        out = lift(NEG_ADC)
        self.assertIn("(res != 0)", out)

    def test_sbb_after_narrow_add(self):
        out = lift(NARROW_ADD_SBB)
        self.assertIn("((cu + cv) >> 8)", out)

    def test_merged_paths_same_width(self):
        out = lift(MERGE_SAME_WIDTH)
        self.assertIn("((cu + cv) >> 8)", out)

    def test_merged_paths_mixed_width_refuses(self):
        # The two paths' flag kinds differ, so the carry is unknown at the
        # merge: refusing to lift beats emitting a stale carry (a counted
        # behavior change: such a function stops lifting until the carry
        # gets its own variable; see the item-4 review).
        r = run_lift(MERGE_MIXED_WIDTH)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("adc after unknown carry", r.stderr)


PARTIAL_BYTE_STORE_LOAD = """\
  401000: mov byte ptr [esp - 8], 0x1
  401007: mov eax, dword ptr [esp - 8]
  40100e: ret
"""

PARTIAL_BYTE_STORE_WORD_LOAD = """\
  401000: mov byte ptr [esp - 8], 0x1
  401007: mov ax, word ptr [esp - 8]
  40100e: ret
"""

UNWRITTEN_DWORD_LOAD = """\
  401000: mov eax, dword ptr [esp - 8]
  401007: ret
"""

FULL_DWORD_STORE_LOAD = """\
  401000: mov dword ptr [esp - 8], ecx
  401007: mov eax, dword ptr [esp - 8]
  40100e: ret
"""

MOVLPS_UNWRITTEN = """\
  401000: movlps xmm0, qword ptr [esp - 8]
  401008: ret
"""

MOVLPS_PARTIAL = """\
  401000: mov byte ptr [esp - 8], 0x1
  401007: movlps xmm0, qword ptr [esp - 8]
  40100f: ret
"""

CVTPS2PD_UNWRITTEN = """\
  401000: cvtps2pd xmm0, qword ptr [esp - 8]
  401008: ret
"""

MOV_REG_EBP_ALIAS = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: mov eax, ebp
  401006: ret
"""

MOV_EBP_FROM_REG = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: mov ebp, eax
  401006: ret
"""

MOV_EBP_ENTRY_OK = """\
  401000: mov eax, ebp
  401003: mov eax, dword ptr [eax + 8]
  40100a: ret
"""

ESP_FLAGS_ADC = """\
  401000: cmp eax, ecx
  401002: add esp, 0x10
  401008: sub esp, 0x10
  40100e: adc eax, ebx
  401010: ret
"""

ESP_FLAGS_JCC = """\
  401000: cmp eax, ecx
  401002: add esp, 0x10
  401008: sub esp, 0x10
  40100e: je 0x401013
  401011: nop
  401013: ret
"""

CW_RESTORE = """\
  401000: fnstcw word ptr [esp - 8]
  401007: fldcw word ptr [esp - 12]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: fldcw word ptr [esp - 8]
  401023: fadd dword ptr [0x500008]
  40102a: ret
"""

CALLEE_PROBE_FAILED = """\
  401000: call 0x401020
  401005: ret
"""

MOVSD_PARTIAL = """\
  401000: mov byte ptr [esp - 8], 0x1
  401007: movsd xmm0, qword ptr [esp - 8]
  40100f: ret
"""

MOVUPS_PARTIAL = """\
  401000: mov byte ptr [esp - 8], 0x1
  401007: movups xmm0, xmmword ptr [esp - 8]
  40100f: ret
"""

SUB_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: sub ebp, 8
  401007: mov eax, dword ptr [ebp - 8]
  40100e: ret
"""

LEA_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: lea ebp, [eax + 8]
  401009: ret
"""

AND_ESP_ADC = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: cmp eax, ecx
  401006: and esp, -0x10
  40100a: adc eax, ebx
  40100c: ret
"""

INC_ESP = """\
  401000: inc esp
  401001: ret
"""

PUSH_ESP = """\
  401000: push esp
  401001: ret
"""

CW_SAVED_WHILE_CHANGED = """\
  401000: fldcw word ptr [esp - 12]
  401007: fld dword ptr [0x500000]
  40100e: fadd dword ptr [0x500004]
  401015: fnstcw word ptr [esp - 8]
  40101c: fldcw word ptr [esp - 8]
  401023: fadd dword ptr [0x500008]
  40102a: ret
"""

CVTT_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: cvttss2si ebp, xmm0
  401009: mov eax, dword ptr [ebp - 8]
  401010: ret
"""

MOVD_ESP = """\
  401000: movd esp, xmm0
  401004: ret
"""

CMOV_ESP = """\
  401000: cmp eax, ecx
  401002: cmove esp, edx
  401005: ret
"""

CW_STORE_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 8]
  401007: fldcw word ptr [esp - 12]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: mov dword ptr [esp - 16], 0x0
  401023: fldcw word ptr [esp - 8]
  40102a: fadd dword ptr [0x500008]
  401031: ret
"""

CW_SSE_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 8]
  401007: fldcw word ptr [esp - 12]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: movss dword ptr [esp - 8], xmm0
  401023: fldcw word ptr [esp - 8]
  40102a: fadd dword ptr [0x500008]
  401031: ret
"""

CVTTSD_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: cvttsd2si ebp, xmm0
  40100a: ret
"""

MOVMSK_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: movmskps ebp, xmm0
  401009: ret
"""

CMOV_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: cmp eax, ecx
  401006: cmove ebp, eax
  401009: ret
"""

MOVD_EBP = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: movd ebp, xmm0
  401008: ret
"""

CVTT_SP = """\
  401000: cvttss2si sp, xmm0
  401005: ret
"""

LABEL_EBP_MISMATCH = """\
  401000: push ebp
  401001: mov ebp, esp
  401004: test eax, eax
  401006: je 0x40100e
  401008: pop ebp
  401009: push ebp
  40100e: sub ebp, 8
  401010: mov eax, dword ptr [ebp - 8]
  401017: add esp, 4
  40101d: ret
"""

NONLOCAL_CONVERGE = """\
  401000: cmp eax, ecx
  401002: je 0x40100d
  401004: add esp, 0x4
  40100a: jmp 0x40100d
  40100d: call dword ptr [eax]
  401012: ret
"""

CVTT_SP_NONLOCAL = """\
  401000: cvttss2si sp, xmm0
  401005: call 0x401020
  40100a: ret
"""

CVTT_BP_NONLOCAL = """\
  401000: cvttss2si bp, xmm0
  401005: call 0x401020
  40100a: ret
"""

LEA_AX = """\
  401000: lea ax, [ecx]
  401003: ret
"""

CW_PUSH_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 4]
  401007: fldcw word ptr [esp - 8]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: lea ecx, [esp + 4]
  401022: push eax
  401023: fldcw word ptr [esp - 4]
  40102a: fadd dword ptr [0x500008]
  401031: ret
"""

CW_REP_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 8]
  401007: fldcw word ptr [esp - 12]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: lea edi, [esp - 8]
  401022: rep stosd
  401024: fldcw word ptr [esp - 8]
  40102b: fadd dword ptr [0x500008]
  401032: ret
"""

CW_REPB_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 8]
  401007: fldcw word ptr [esp - 12]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: lea edi, [esp - 8]
  401022: rep stosb
  401024: fldcw word ptr [esp - 8]
  40102b: fadd dword ptr [0x500008]
  401032: ret
"""

CMOV_MEM_DEST = """\
  401000: cmp eax, ecx
  401002: cmove dword ptr [0x500000], eax
  401008: ret
"""

CW_CALL_OVERWRITE = """\
  401000: fnstcw word ptr [esp - 4]
  401007: fldcw word ptr [esp - 8]
  40100e: fld dword ptr [0x500000]
  401015: fadd dword ptr [0x500004]
  40101c: call dword ptr [eax]
  401022: fldcw word ptr [esp - 4]
  401029: fadd dword ptr [0x500008]
  401030: ret
"""


class FrameLoadTest(unittest.TestCase):
    def test_partial_store_merges_guest_bytes(self):
        # TOOLS-01: the byte store covers byte 0 only; bytes 1-3 must come
        # from the guest stack, not uninitialised Fr bytes.
        out = lift(PARTIAL_BYTE_STORE_LOAD)
        self.assertIn("FrRd<uint8_t>(Fr,", out)
        self.assertIn("Rd<uint8_t>(uint32_t(fbE + 0xfffffff8u) + 1u)", out)
        self.assertNotIn("FrRd<uint32_t>", out)

    def test_partial_word_load_refused(self):
        # The merge below is typed uint32_t regardless: refusing a
        # narrower partial load beats emitting it under the wrong type.
        r = run_lift(PARTIAL_BYTE_STORE_WORD_LOAD)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("partial frame load as uint16_t", r.stderr)

    def test_unwritten_load_reads_guest_stack(self):
        out = lift(UNWRITTEN_DWORD_LOAD)
        self.assertIn("Rd<uint32_t>(uint32_t(fbE + 0xfffffff8u))", out)
        self.assertNotIn("FrRd<uint32_t>", out)

    def test_full_store_loads_from_frame(self):
        out = lift(FULL_DWORD_STORE_LOAD)
        self.assertIn("FrRd<uint32_t>(Fr,", out)
        self.assertNotIn("Rd<uint8_t>", out)

    def test_movlps_unwritten_reads_guest(self):
        # TOOLS-01: this path bypassed the fallback entirely.
        out = lift(MOVLPS_UNWRITTEN)
        self.assertIn("Rd<uint32_t>(uint32_t(fbE + 0xfffffff8u))", out)
        self.assertNotIn("FrRd<uint32_t>", out)

    def test_movlps_partial_merges(self):
        out = lift(MOVLPS_PARTIAL)
        self.assertIn("FrRd<uint8_t>(Fr,", out)
        self.assertIn("X0.l[1] = Rd<uint32_t>(uint32_t(fbE +", out)
        self.assertNotIn("FrRd<uint32_t>", out)

    def test_cvtps2pd_unwritten_reads_guest(self):
        out = lift(CVTPS2PD_UNWRITTEN)
        self.assertIn("Rd<uint32_t>(uint32_t(fbE + 0xfffffff8u))", out)
        self.assertNotIn("FrRd", out)

    def test_movsd_partial_merges_double(self):
        # The double is built from the merged low dword and the guest high.
        out = lift(MOVSD_PARTIAL)
        self.assertIn("FrRd<uint8_t>(Fr,", out)
        self.assertIn("Rd<uint8_t>(uint32_t(fbE + 0xfffffff8u) + 1u)", out)
        self.assertIn("<< 32", out)
        self.assertNotIn("FrRd<uint32_t>", out)

    def test_movups_partial_merges_lanes(self):
        out = lift(MOVUPS_PARTIAL)
        self.assertIn("FrRd<uint8_t>(Fr,", out)
        self.assertIn("Rd<uint8_t>(uint32_t(fbE + 0xfffffff8u) + 1u)", out)
        self.assertIn("V{", out)
        self.assertIn("Rd<uint32_t>(uint32_t(fbE +", out)
        self.assertNotIn("FrRd<uint32_t>", out)


class EbpAliasTest(unittest.TestCase):
    def test_mov_reg_ebp_refused_in_local_frame(self):
        # TOOLS-02: [eax] would read the guest stack while [ebp] reads Fr.
        r = run_lift(MOV_REG_EBP_ALIAS)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ebp copied", r.stderr)

    def test_mov_ebp_from_reg_refused_in_local_frame(self):
        r = run_lift(MOV_EBP_FROM_REG)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ebp copied", r.stderr)

    def test_sub_ebp_refused_in_local_frame(self):
        # Non-mov writers of ebp stale the frame displacement just as a
        # copy does: [ebp-8] after sub ebp, 8 must not lift.
        r = run_lift(SUB_EBP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ebp written", r.stderr)

    def test_lea_ebp_refused_in_local_frame(self):
        r = run_lift(LEA_EBP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ebp written", r.stderr)

    def test_cvtt_destroys_ebp_refused(self):
        # SSE conversion destinations bypass store(): they must refuse too.
        r = run_lift(CVTT_EBP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ebp written", r.stderr)

    def test_movd_esp_refused_local(self):
        r = run_lift(MOVD_ESP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp in local mode", r.stderr)

    def test_cmov_esp_refused_local(self):
        r = run_lift(CMOV_ESP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp in local mode", r.stderr)

    def test_sse_gp_destinations_refused(self):
        for listing in (CVTTSD_EBP, MOVMSK_EBP, CMOV_EBP, MOVD_EBP):
            r = run_lift(listing)
            self.assertNotEqual(r.returncode, 0, listing)
            self.assertIn("ebp written", r.stderr, listing)

    def test_cvtt_sp_refused_local(self):
        r = run_lift(CVTT_SP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp/sp destination not modelled", r.stderr)

    def test_cvtt_sp_refused_nonlocal_too(self):
        r = run_lift(CVTT_SP_NONLOCAL)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp/sp destination not modelled", r.stderr)

    def test_lea_ax_refused(self):
        # 16-bit direct destinations have no declared variable to emit.
        r = run_lift(LEA_AX)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ax destination not modelled", r.stderr)

    def test_cmov_memory_destination_refused(self):
        r = run_lift(CMOV_MEM_DEST)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("destination not modelled", r.stderr)

    def test_cvtt_bp_refused_nonlocal(self):
        # bp has no declared local in the output: a direct assignment to it
        # is refused too (through store() it keeps working via R16).
        r = run_lift(CVTT_BP_NONLOCAL)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("bp destination not modelled", r.stderr)

    def test_label_with_divergent_ebp_frame_refused(self):
        # One path keeps mov ebp, esp's frame, the other popped it: the
        # label's ebp state differs, so the lift refuses.
        r = run_lift(LABEL_EBP_MISMATCH)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("stack state differs", r.stderr)

    def test_nonlocal_paths_may_converge(self):
        # Guest-stack paths legitimately differ in esp: not a refusal.
        lift(NONLOCAL_CONVERGE)

    def test_mov_from_entry_ebp_allowed(self):
        # No ebp frame of this function's own: ebp is the caller's, and an
        # [eax] through the copy is a plain guest access.
        out = lift(MOV_EBP_ENTRY_OK)
        self.assertIn("eax = ebp;", out)
        self.assertIn("eax + 0x8u", out)


class EspFlagsTest(unittest.TestCase):
    def test_adc_after_esp_arithmetic_refused(self):
        # TOOLS-04: add esp overwrites the flags; the cmp carry is stale.
        r = run_lift(ESP_FLAGS_ADC)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("adc after unknown carry", r.stderr)

    def test_jcc_after_esp_arithmetic_refused(self):
        r = run_lift(ESP_FLAGS_JCC)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("without known flags", r.stderr)

    def test_and_esp_local_clears_flags(self):
        # The local-mode and esp path returns early: it must clear too.
        r = run_lift(AND_ESP_ADC)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("adc after unknown carry", r.stderr)

    def test_inc_esp_is_a_clean_failure(self):
        r = run_lift(INC_ESP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp arithmetic", r.stderr)
        self.assertNotIn("Traceback", r.stderr)

    def test_push_esp_local_refused(self):
        r = run_lift(PUSH_ESP)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("esp in local mode", r.stderr)


class CwRestoreTest(unittest.TestCase):
    def test_restoring_saved_word_clears_changed(self):
        # TOOLS-08: only the fldcw of another word leaves the control word
        # changed; reloading the saved word must not emit CheckCw again.
        out = lift(CW_RESTORE)
        self.assertEqual(out.count("CheckCw"), 1)

    def test_word_saved_while_changed_does_not_restore(self):
        # Saving the already-changed word and reloading it is no restore.
        out = lift(CW_SAVED_WHILE_CHANGED)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_store_over_saved_word_forgets_it(self):
        # Any store may overwrite the saved slot (here an unrelated one):
        # the reload afterwards is no restore, so it is logged again.
        out = lift(CW_STORE_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_sse_store_over_saved_word_forgets_it(self):
        out = lift(CW_SSE_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_call_over_saved_word_forgets_it(self):
        # The return address is written below esp, over a saved [esp-4].
        out = lift(CW_CALL_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_push_over_saved_word_forgets_it(self):
        out = lift(CW_PUSH_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_rep_over_saved_word_forgets_it(self):
        # No store() between fnstcw and the rep: only the rep clear counts.
        out = lift(CW_REP_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)

    def test_repb_over_saved_word_forgets_it(self):
        out = lift(CW_REPB_OVERWRITE)
        self.assertEqual(out.count("CheckCw"), 2)


class CalleeProbeTest(unittest.TestCase):
    def test_failed_probe_is_noted_not_silent(self):
        # 0x401020 is in symbols/gtaiv/functions.tsv, but the fake listing
        # cannot lift it, so the --ret-fd probe fails. The caller still
        # lifts (the annotation has no consumer today) but says so.
        out = lift(CALLEE_PROBE_FAILED)
        self.assertIn("probe failed", out)
        self.assertIn("00401020", out)


class JumpTableBoundTest(unittest.TestCase):
    @staticmethod
    def bound(prev, reg="eax"):
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            "complete_jumptables", ROOT / "tools" / "complete_jumptables.py")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.bound(prev, reg)

    def test_ja_counts_one_more_than_jae(self):
        # TOOLS-14: cmp reg, 9; ja -> entries 0..9; jae -> entries 0..8.
        self.assertEqual(self.bound(["cmpl $0x9, %eax", "ja 0x401000"]), 10)
        self.assertEqual(self.bound(["cmpl $0x9, %eax", "jae 0x401000"]), 9)

    def test_pushed_bound_jae(self):
        prev = ["pushl $0x9", "popl %ecx", "cmpl %ecx, %eax", "jae 0x401000"]
        self.assertEqual(self.bound(prev), 9)

    def test_other_conditions_have_no_bound(self):
        self.assertIsNone(self.bound(["cmpl $0x9, %eax", "jb 0x401000"]))
        self.assertIsNone(self.bound(["cmpl $0x9, %eax", "jmp 0x401000"]))


if __name__ == "__main__":
    unittest.main()
