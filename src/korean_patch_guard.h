// Bounds the KoreanPatch ini and web-table files (src/korean_patch.cpp)
// can state, before the game reads them: a compact atlas exists only with
// a positive column count and cell sizes, a glyph's column and row come
// from that count, and a web entry must lie inside the string pool.
// Pure checks, so the tests (tests/korean_patch_guard_test.cpp) need none
// of the game's code.

#pragma once

#include <cstdint>

namespace gtaiv_korean_patch {

// Whether an atlas section with these values can be the compact kind:
// every value comes from the ini, so each must be checked where it is
// used, not only where the glyphs were read.
inline bool CompactReady(int cols, float cell, float cell_v) {
  return cols > 0 && cell > 0.0f && cell_v > 0.0f;
}

// A mapped glyph's column and row in a compact atlas of `cols` columns.
// False (and no division) when cols is not positive.
inline bool GlyphCell(uint32_t mapped, int cols, int* col, int* row) {
  if (cols <= 0) return false;
  *col = int(mapped % uint32_t(cols));
  *row = int(mapped / uint32_t(cols));
  return true;
}

// Whether a web entry's [offset, offset+len) lies inside the pool. A
// zero length is a blank entry pointing at a terminator in the pool.
inline bool WebEntryInPool(uint32_t offset, uint32_t len, uint32_t pool_size) {
  return offset < pool_size && len <= pool_size - offset;
}

}  // namespace gtaiv_korean_patch
