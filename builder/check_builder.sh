#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

checks=$(mktemp -d)
trap 'rm -rf "$checks"' EXIT

compile_check() {
  local name=$1 source
  local output=${2:-$checks/$name}
  local extra=("${@:3}")
  local sources=()
  for source in builder/Sources/*.swift; do
    [[ $source == builder/Sources/App.swift ]] || sources+=("$source")
  done
  xcrun swiftc -warnings-as-errors -swift-version 5 -parse-as-library \
    ${extra[@]+"${extra[@]}"} "${sources[@]}" "builder/Checks/$name.swift" -o "$output"
}

compile_app() {
  # App.swift (SwiftUI) needs a full Xcode; the Command Line Tools alone
  # have no SwiftUI macro plugin. Say so instead of silently not looking.
  local devdir
  devdir=$(xcode-select -p 2>/dev/null || true)
  devdir=${devdir%/}
  if [[ $devdir == *.app/Contents/Developer ]]; then
    DEVELOPER_DIR=$devdir xcrun swiftc -O -warnings-as-errors -parse-as-library \
      -target arm64-apple-macos14.0 -swift-version 5 \
      builder/Sources/*.swift -o "$checks/BuilderApp"
  elif [[ -z $devdir ]]; then
    echo "check_builder: App.swift not compiled (xcode-select has no developer directory)" >&2
  else
    echo "check_builder: App.swift not compiled (needs full Xcode; only the Command Line Tools are here)" >&2
  fi
}

case "${1:-}" in
  "")
    compile_check GameInputCheck
    compile_check RadioRestorationCheck
    compile_check InstallCheck
    compile_check IconCheck
    compile_check BuilderCheck
    "$checks/GameInputCheck"
    "$checks/RadioRestorationCheck"
    "$checks/InstallCheck"
    "$checks/IconCheck"
    "$checks/BuilderCheck"
    compile_app
    ;;
  game)
    shift
    if [[ $# == 0 ]]; then
      compile_check GameInputCheck
      "$checks/GameInputCheck"
    else
      app="$checks/GameInputCheck.app"
      mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
      cp builder/Info.plist "$app/Contents/Info.plist"
      builder/bundle_7zz.sh "$app/Contents/Resources"
      compile_check GameInputCheck "$app/Contents/MacOS/Builder"
      "$app/Contents/MacOS/Builder" "$@"
    fi
    ;;
  radio)
    shift
    compile_check RadioRestorationCheck
    "$checks/RadioRestorationCheck" "$@"
    ;;
  icon)
    shift
    compile_check IconCheck "$checks/IconCheck" -O
    "$checks/IconCheck" "$@"
    ;;
  *)
    echo "Usage: builder/check_builder.sh [game PATCH_8 [GAME_FOLDER] | radio DATA1_DAT RESTORATION_RPF | icon GAME_FOLDER REFERENCE_ICONS]" >&2
    exit 2
    ;;
esac
