// The KoreanPatch ini/web guards (src/korean_patch_guard.h).

#include <cstdio>

#include "korean_patch_guard.h"

namespace {

namespace kp = gtaiv_korean_patch;

bool CompactReady() {
  const bool ok = kp::CompactReady(16, 0.02f, 0.02f) && !kp::CompactReady(0, 0.02f, 0.02f) &&
                  !kp::CompactReady(-3, 0.02f, 0.02f) && !kp::CompactReady(16, 0.0f, 0.02f) &&
                  !kp::CompactReady(16, 0.02f, -1.0f);
  std::printf("%s compact needs positive cols and cells\n", ok ? "ok  " : "FAIL");
  return ok;
}

bool GlyphCell() {
  int col = -1, row = -1;
  // 37 in 16 columns is column 5, row 2; a non-positive count never divides.
  const bool ok = kp::GlyphCell(37, 16, &col, &row) && col == 5 && row == 2 && !kp::GlyphCell(37, 0, &col, &row) &&
                  !kp::GlyphCell(37, -2, &col, &row);
  std::printf("%s glyph cell divides only by a positive cols\n", ok ? "ok  " : "FAIL");
  return ok;
}

bool WebEntryInPool() {
  // [offset, offset+len) inside a 100-byte pool; overruns are out, a
  // zero-length entry at a pool byte is in.
  const bool ok = kp::WebEntryInPool(0, 1, 100) && kp::WebEntryInPool(90, 10, 100) &&
                  kp::WebEntryInPool(0, 0, 100) && !kp::WebEntryInPool(90, 11, 100) &&
                  !kp::WebEntryInPool(100, 1, 100) && !kp::WebEntryInPool(0, 1, 0);
  std::printf("%s web entry must lie in the pool\n", ok ? "ok  " : "FAIL");
  return ok;
}

}  // namespace

int main() {
  bool ok = true;
  ok &= CompactReady();
  ok &= GlyphCell();
  ok &= WebEntryInPool();
  std::printf("%s\n", ok ? "korean_patch_guard: ok" : "korean_patch_guard: FAILURES");
  return ok ? 0 : 1;
}
