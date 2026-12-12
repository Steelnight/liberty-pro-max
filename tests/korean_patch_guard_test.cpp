// The KoreanPatch ini/web guards (src/korean_patch_guard.h).

#include <cmath>
#include <cstdio>
#include <limits>

#include "korean_patch_guard.h"

namespace {

namespace kp = gtaiv_korean_patch;

bool CompactReady() {
  const float inf = std::numeric_limits<float>::infinity();
  const float nan = std::numeric_limits<float>::quiet_NaN();
  const bool ok = kp::CompactReady(16, 0.02f, 0.02f) && kp::CompactReady(16, 1.0f, 1.0f) &&
                  !kp::CompactReady(0, 0.02f, 0.02f) && !kp::CompactReady(-3, 0.02f, 0.02f) &&
                  !kp::CompactReady(16, 0.0f, 0.02f) && !kp::CompactReady(16, 0.02f, -1.0f) &&
                  !kp::CompactReady(16, inf, 0.02f) && !kp::CompactReady(16, 0.02f, inf) &&
                  !kp::CompactReady(16, nan, 0.02f) && !kp::CompactReady(16, 0.02f, nan) &&
                  !kp::CompactReady(16, 2.0f, 0.02f) && !kp::CompactReady(16, 0.02f, 2.0f);
  std::printf("%s compact needs positive finite cells of at most 1\n", ok ? "ok  " : "FAIL");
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

bool WebTableHeaderOk() {
  // A header is loadable only with the magic, at most the size cap, and
  // its entries table inside the file; the count must not wrap the
  // table size past the file end.
  const bool ok = kp::WebTableHeaderOk(true, 8, 0) && kp::WebTableHeaderOk(true, 24, 1) &&
                  kp::WebTableHeaderOk(true, 100, 2) && kp::WebTableHeaderOk(true, kp::kWebTableMaxBytes, 0) &&
                  !kp::WebTableHeaderOk(false, 100, 2) && !kp::WebTableHeaderOk(true, 7, 0) &&
                  !kp::WebTableHeaderOk(true, 100, 7) && !kp::WebTableHeaderOk(true, kp::kWebTableMaxBytes + 1, 0) &&
                  !kp::WebTableHeaderOk(true, 100, 0xFFFFFFFFu);
  std::printf("%s web table header must fit the file and the cap\n", ok ? "ok  " : "FAIL");
  return ok;
}

bool WebEntryKeep() {
  // Pool "ab\0cd\0ef": kept entries lie in it and, unless blank, hold a
  // terminator within their own bytes; a blank entry is kept for the
  // hook to judge its byte.
  const uint8_t pool[] = {'a', 'b', 0, 'c', 'd', 0, 'e', 'f'};
  const bool ok = kp::WebEntryKeep(pool, 0, 3, 8) && kp::WebEntryKeep(pool, 3, 3, 8) &&
                  kp::WebEntryKeep(pool, 6, 0, 8) && !kp::WebEntryKeep(pool, 0, 2, 8) &&
                  !kp::WebEntryKeep(pool, 6, 2, 8) && !kp::WebEntryKeep(pool, 8, 0, 8) &&
                  !kp::WebEntryKeep(pool, 7, 2, 8) && !kp::WebEntryKeep(pool, 0, 9, 8);
  std::printf("%s web entry needs a terminator in its own bytes\n", ok ? "ok  " : "FAIL");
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
  ok &= WebTableHeaderOk();
  ok &= WebEntryKeep();
  std::printf("%s\n", ok ? "korean_patch_guard: ok" : "korean_patch_guard: FAILURES");
  return ok ? 0 : 1;
}
