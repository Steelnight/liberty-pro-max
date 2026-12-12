// Now playing's text handling (src/now_playing_text.h).

#include <cstdio>
#include <string>

#include "now_playing_text.h"

namespace {

namespace np = gtaiv_now_playing;

bool Title(const char* zit, const char* want) {
  const std::string got = np::Title(zit);
  const bool ok = got == want;
  std::printf("%s title \"%s\" -> \"%s\"%s\n", ok ? "ok  " : "FAIL", zit, got.c_str(),
              ok ? "" : (std::string(" (want \"") + want + ")").c_str());
  return ok;
}

bool LabelKey() {
  // TM_82_136 in lower case is the same key as in upper case.
  const bool ok = np::LabelKey("TM_82_136") == 0xBB2DBC82u && np::LabelKey("tm_82_136") == 0xBB2DBC82u &&
                  np::LabelKey("") == 0;
  std::printf("%s label key hashes case-insensitively\n", ok ? "ok  " : "FAIL");
  return ok;
}

}  // namespace

int main() {
  bool ok = true;
  ok &= Title("ZiT! Spotted THE WHO: The Seeker", "THE WHO: The Seeker");
  ok &= Title("ZiT! Localizou ABBA: Waterloo", "ABBA: Waterloo");
  ok &= Title("ZiT! Spotted ABBA: Waterloo", "ABBA: Waterloo");
  // A two-word verb: the second word stays rather than cutting the artist.
  ok &= Title("ZiT! Tout vu THE WHO: The Seeker", "vu THE WHO: The Seeker");
  // No "<artist>: <song>" shape: nothing is cut.
  ok &= Title("ZiT! Spotted THE WHO - The Seeker", "Spotted THE WHO - The Seeker");
  // No verb at all: indistinguishable from a one-word verb, first word lost.
  ok &= Title("ZiT! THE WHO: The Seeker", "WHO: The Seeker");
  // An empty artist is not the "<artist>: <song>" shape either.
  ok &= Title("ZiT! Spotted : Song", "Spotted : Song");
  ok &= Title("Some other text", "");
  ok &= Title("ZiT!Spotted ABBA: Waterloo", "");
  ok &= Title("ZiT! ", "");
  ok &= Title("ZiT! Spotted", "");
  ok &= Title("", "");
  ok &= LabelKey();
  std::printf("%s\n", ok ? "now_playing_text: ok" : "now_playing_text: FAILURES");
  return ok ? 0 : 1;
}
