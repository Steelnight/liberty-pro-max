// The extended shaders' frame constants (src/ff_shaders.cpp) as one
// batch: SetVertex/PixelShaderConstantF takes a count, so consecutive
// registers are one guest call instead of one per register (the frame's
// 23 writes are 5 runs). Pure grouping, so the tests
// (tests/ff_constant_batch_test.cpp) need none of the game's code.

#pragma once

#include <algorithm>
#include <cstdint>

namespace gtaiv_ff_constants {

struct ConstantBatch {
  struct Write {
    bool pixel;
    uint32_t reg;
    float v[4];
  };
  struct Run {
    bool pixel;
    uint32_t reg;
    int count;
  };
  // Room for every write FrameConstants + SkyConstants make (23).
  Write writes[32];
  int count = 0;

  void Add(bool pixel, uint32_t reg, const float (&v)[4]) {
    // Past capacity the write is dropped (never a stack smash): the call
    // sites add 23 + 2, and a 33rd would show as a missing constant to
    // recount against, not as memory corruption.
    if (count < 32) writes[count++] = Write{pixel, reg, {v[0], v[1], v[2], v[3]}};
  }

  // Sorts the writes (vertex first, then by register; the writes are
  // distinct (kind, reg) by construction at the call sites) and fills
  // runs of consecutive registers in one kind, in that order. Returns
  // the run count (at most max_runs; the writes stay sorted either way).
  int Runs(Run* runs, int max_runs) {
    std::stable_sort(writes, writes + count, [](const Write& a, const Write& b) {
      if (a.pixel != b.pixel) return !a.pixel;
      return a.reg < b.reg;
    });
    int n = 0;
    for (int i = 0; i < count;) {
      int j = i + 1;
      while (j < count && writes[j].pixel == writes[i].pixel &&
             writes[j].reg == writes[i].reg + uint32_t(j - i))
        j++;
      if (n < max_runs) runs[n++] = Run{writes[i].pixel, writes[i].reg, j - i};
      i = j;
    }
    return n;
  }
};

}  // namespace gtaiv_ff_constants
