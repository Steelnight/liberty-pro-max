// The frame constants' runs (src/ff_constant_batch.h): the frame's real
// write set (FrameConstants + SkyConstants in src/ff_shaders.cpp) groups
// into vertex 228-229, vertex 231-237, pixel 208, pixel 210-218 and
// pixel 220-223 - five guest calls instead of twenty-three.

#include <cstdio>

#include "ff_constant_batch.h"

namespace {

namespace ff = gtaiv_ff_constants;

int failures = 0;

void Check(bool ok, const char* what) {
  std::printf("%s %s\n", ok ? "ok" : "FAIL", what);
  if (!ok) failures++;
}

void FrameWrites() {
  ff::ConstantBatch b;
  // The real set, in the order ff_shaders.cpp adds them.
  const struct {
    bool pixel;
    uint32_t reg;
  } kFrame[] = {{false, 233}, {true, 218}, {true, 217}, {true, 220}, {true, 221}, {true, 222}, {true, 223},
                {true, 211}, {false, 235}, {true, 210}, {false, 236}, {false, 237}, {true, 208}};
  const struct {
    bool pixel;
    uint32_t reg;
  } kSky[] = {{true, 212}, {false, 228}, {true, 213}, {false, 229}, {true, 214},
              {false, 234}, {true, 215}, {false, 231}, {true, 216}, {false, 232}};
  // Each write carries its own register in v[0] (pixel offset by 256), so
  // a value/register mix-up through the sort cannot pass unnoticed.
  for (const auto& w : kFrame) {
    const float v[4] = {float(w.reg + (w.pixel ? 256 : 0)), 0, 0, 0};
    b.Add(w.pixel, w.reg, v);
  }
  for (const auto& w : kSky) {
    const float v[4] = {float(w.reg + (w.pixel ? 256 : 0)), 0, 0, 0};
    b.Add(w.pixel, w.reg, v);
  }
  ff::ConstantBatch::Run runs[32];
  const int n = b.Runs(runs, 32);
  const ff::ConstantBatch::Run want[] = {{false, 228, 2}, {false, 231, 7}, {true, 208, 1},
                                         {true, 210, 9}, {true, 220, 4}};
  bool ok = n == 5 && b.count == 23;
  for (int i = 0; ok && i < n; i++)
    ok = runs[i].pixel == want[i].pixel && runs[i].reg == want[i].reg && runs[i].count == want[i].count;
  // The sorted writes are in (vertex, pixel) register order, each still
  // carrying the value added for its own register.
  for (int i = 0; ok && i < b.count; i++) {
    const ff::ConstantBatch::Write& w = b.writes[i];
    ok = w.v[0] == float(w.reg + (w.pixel ? 256 : 0));
    if (i > 0) {
      const ff::ConstantBatch::Write& p = b.writes[i - 1];
      ok = ok && !(p.pixel && !w.pixel) && (p.pixel != w.pixel || w.reg > p.reg);
    }
  }
  Check(ok, "frame+sky writes group into 5 runs (vertex 228-237, pixel 208/210-218/220-223)");
}

void SmallCases() {
  const float v[4] = {0, 0, 0, 0};
  ff::ConstantBatch empty;
  ff::ConstantBatch::Run runs[32];
  Check(empty.Runs(runs, 32) == 0, "no writes, no runs");
  ff::ConstantBatch one;
  one.Add(true, 7, v);
  Check(one.Runs(runs, 32) == 1 && runs[0].reg == 7 && runs[0].count == 1, "one write, one run");
  // The same register number in both kinds stays two runs, vertex first.
  ff::ConstantBatch both;
  both.Add(true, 233, v);
  both.Add(false, 233, v);
  Check(both.Runs(runs, 32) == 2 && !runs[0].pixel && runs[1].pixel, "vertex and pixel 233 are separate runs");
  // Duplicate registers keep add order (stable sort: last add wins at the
  // guest). Sixteen 210s interleaved with descending distinct registers:
  // an unstable sort reorders the 210 values, a stable one keeps them
  // ascending - small already-sorted inputs would pass either way.
  ff::ConstantBatch dup;
  for (int i = 0; i < 16; i++) {
    const float tagged[4] = {float(100 + i), 0, 0, 0};
    dup.Add(true, 210, tagged);
    dup.Add(true, uint32_t(230 - i), v);
  }
  // 17 runs: the sixteen 210s each alone (a duplicate is not consecutive
  // with itself) plus 215-230 as one run.
  const int dup_runs = dup.Runs(runs, 32);
  bool ascending = dup.count == 32;
  for (int i = 0; ascending && i < 16; i++)
    ascending = dup.writes[i].reg == 210 && dup.writes[i].v[0] == float(100 + i);
  Check(dup_runs == 17 && ascending, "duplicate registers keep add order");
  // Past capacity the write is dropped, never past the array.
  ff::ConstantBatch full;
  for (int i = 0; i < 40; i++) full.Add(true, uint32_t(i), v);
  Check(full.count == 32 && full.writes[0].reg == 0 && full.writes[31].reg == 31, "writes past 32 are dropped");
}

}  // namespace

int main() {
  FrameWrites();
  SmallCases();
  return failures ? 1 : 0;
}
