// Walking a folder the player supplied (mods, the update folder): every
// regular file below a root, without ever following a directory symlink.
// A cyclic link in downloaded mod content would otherwise multiply the
// walk without bound at startup. Symlinks to files are followed (they
// cannot cycle); a directory that cannot be opened is skipped, not fatal
// to the rest of the scan. Plain C++: tests/dir_scan_test.cpp checks it.
#pragma once

#include <filesystem>
#include <functional>
#include <system_error>
#include <utility>
#include <vector>

namespace dir_scan {

// Folders deeper than this below the root are not entered.
inline constexpr int kMaxDepth = 32;

inline void Walk(const std::filesystem::path& root,
                 const std::function<void(const std::filesystem::path&)>& fn,
                 const std::function<void(const std::filesystem::path&)>& on_skipped_dir_link = {}) {
  namespace fs = std::filesystem;
  std::vector<std::pair<fs::path, int>> stack{{root, 0}};
  while (!stack.empty()) {
    const auto [dir, depth] = stack.back();
    stack.pop_back();
    std::error_code ec;
    for (fs::directory_iterator it(dir, fs::directory_options::skip_permission_denied, ec), end;
         !ec && it != end; it.increment(ec)) {
      const fs::path path = it->path();
      std::error_code sec;
      const bool link = it->is_symlink(sec);
      if (!link && it->is_directory(sec)) {
        if (depth < kMaxDepth) stack.emplace_back(path, depth + 1);
      } else if (link && it->is_directory(sec)) {
        if (on_skipped_dir_link) on_skipped_dir_link(path);
      } else if (it->is_regular_file(sec)) {
        fn(path);
      }
    }
  }
}

}  // namespace dir_scan
