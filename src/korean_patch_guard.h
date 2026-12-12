// Bounds the KoreanPatch ini and web-table files (src/korean_patch.cpp)
// can state, before the game reads them: a compact atlas exists only with
// a positive column count and cell sizes, a glyph's column and row come
// from that count, and a web entry must lie inside the string pool.
// Pure checks, so the tests (tests/korean_patch_guard_test.cpp) need none
// of the game's code.

#pragma once

#include <cmath>
#include <cstdint>

namespace gtaiv_korean_patch {

// Whether an atlas section with these values can be the compact kind:
// every value comes from the ini, so each must be checked where it is
// used, not only where the glyphs were read. A cell is a share of the
// texture: finite and at most 1 (an infinite or huge ini value is not).
inline bool CompactReady(int cols, float cell, float cell_v) {
  return cols > 0 && std::isfinite(cell) && cell > 0.0f && cell <= 1.0f && std::isfinite(cell_v) && cell_v > 0.0f &&
         cell_v <= 1.0f;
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

// The largest KoreanPatch_web.dat loaded whole into memory.
constexpr uint64_t kWebTableMaxBytes = 64ull * 1024 * 1024;

// Whether a KPW1 file of `file_size` bytes declaring `count` entries can
// be loaded: the magic, a generous size cap, and the entries table
// inside the file, all checked before the file is read whole (a huge
// crafted file must not reach the allocation). The pool left over must
// also fit the uint32_t it is stored as.
inline bool WebTableHeaderOk(bool magic_ok, uint64_t file_size, uint32_t count) {
  if (!magic_ok || file_size < 8 || file_size > kWebTableMaxBytes) return false;
  const uint64_t table_bytes = uint64_t(count) * 16u;
  if (table_bytes > file_size - 8) return false;
  return file_size - 8 - table_bytes <= 0xFFFF'FFFFull;
}

// Whether an entry loaded from the pool can be kept: it must lie in the
// pool, and a non-blank entry needs a terminator inside its own bytes
// (the guest reads the string at its offset as a C string, past the
// entry's len if none is there). A blank (zero-length) entry is kept as
// the hook leaves it: the hook itself checks the byte at its offset is
// the terminator it points at.
inline bool WebEntryKeep(const uint8_t* pool, uint32_t offset, uint32_t len, uint32_t pool_size) {
  if (!WebEntryInPool(offset, len, pool_size)) return false;
  if (len == 0) return true;
  for (uint32_t i = 0; i < len; ++i)
    if (pool[offset + i] == 0) return true;
  return false;
}

}  // namespace gtaiv_korean_patch
