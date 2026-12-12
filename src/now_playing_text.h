// Now playing's text handling (src/now_playing.cpp): the label key of a
// track's text, and that text without ZiT's own words. Header-only so the
// tests (tests/now_playing_text_test.cpp) need none of the game's code.

#pragma once

#include <cstdint>
#include <string>

namespace gtaiv_now_playing {

// A text label's key: the one-at-a-time hash of the label in lower case.
inline uint32_t LabelKey(const std::string& label) {
  uint32_t h = 0;
  for (char ch : label) {
    h += uint8_t(ch >= 'A' && ch <= 'Z' ? ch - 'A' + 'a' : ch);
    h += h << 10;
    h ^= h >> 6;
  }
  h += h << 3;
  h ^= h >> 11;
  h += h << 15;
  return h;
}

// "ZiT! Spotted THE WHO: The Seeker" (or a translation's "ZiT! Localizou
// ...") -> "THE WHO: The Seeker". Empty for a text that is not ZiT's (a key
// the language does not have).
//
// ZiT's verb ("Spotted") is one word in every retail language, but a
// modded text need not keep it so, and the artist's name may itself be
// several words. So: drop the verb only when what follows still has the
// "<artist>: <song>" shape; otherwise keep it rather than guess where it
// ends. When a verb word is present the worst case is it left showing,
// never a cut artist; a text with no verb at all is indistinguishable
// from that shape and loses its first word instead.
inline std::string Title(const std::string& zit) {
  if (zit.rfind("ZiT! ", 0) != 0) return {};
  const std::string rest = zit.substr(5);
  const size_t at = rest.find(' ');
  if (at == std::string::npos || at + 1 >= rest.size()) return {};
  const std::string tail = rest.substr(at + 1);
  const size_t colon = tail.find(": ");
  return colon != std::string::npos && colon > 0 ? tail : rest;
}

}  // namespace gtaiv_now_playing
