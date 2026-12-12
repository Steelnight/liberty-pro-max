// The Builder's windowless arguments, parsed on their own (App.swift is
// the window): a malformed --build/--snapshot is an error here (exit 2 in
// App.swift), never a fall-through into the GUI nobody asked for.

import Foundation

enum BuilderArgs {
  case gui
  case snapshot(URL)
  case build(game: URL, patch: URL?, radio: URL?, fusionFix: URL?, options: RadioOptions)
  case bad(String)

  static func parse(_ args: [String]) -> BuilderArgs {
    func value(after i: Int) -> String? {
      guard args.indices.contains(i + 1), !args[i + 1].hasPrefix("--") else { return nil }
      return args[i + 1]
    }
    let known = ["--snapshot", "--build", "--patch", "--radio", "--fusionfix",
                 "--radio-post-cut", "--radio-beta", "--radio-shared"]
    if let unknown = args.first(where: { $0.hasPrefix("--") && !known.contains($0) }) {
      return .bad("Unknown argument \(unknown).")
    }
    if args.contains("--snapshot"), args.contains("--build") {
      return .bad("Supply only one of --snapshot and --build.")
    }
    if let i = args.firstIndex(of: "--snapshot") {
      if args.contains(where: { ["--patch", "--radio", "--fusionfix", "--radio-post-cut",
                                 "--radio-beta", "--radio-shared"].contains($0) }) {
        return .bad("The --build flags belong with --build, not --snapshot.")
      }
      guard let path = value(after: i) else { return .bad("Supply --snapshot /path/to/output.png.") }
      return .snapshot(URL(fileURLWithPath: path))
    }
    if let i = args.firstIndex(of: "--build") {
      guard let game = value(after: i) else { return .bad("Supply --build GAME_FOLDER.") }
      func file(_ flag: String) -> URL? {
        guard let j = args.firstIndex(of: flag), let path = value(after: j) else { return nil }
        return URL(fileURLWithPath: path)
      }
      let patch = file("--patch")
      if args.contains("--patch"), patch == nil {
        return .bad("Supply --patch PATCH_8_INSTALLER.")
      }
      let fusionFix = file("--fusionfix")
      if args.contains("--fusionfix"), fusionFix == nil {
        return .bad("Supply --fusionfix /path/to/GTAIV.EFLC.FusionFix.zip.")
      }
      let radio = file("--radio")
      if args.contains("--radio"), radio == nil {
        return .bad("Supply --radio data1.dat or --radio RADIO_RESTORATION.rpf.")
      }
      let options = RadioOptions(postCut: args.contains("--radio-post-cut"),
                                 beta: args.contains("--radio-beta"), split: !args.contains("--radio-shared"))
      return .build(game: URL(fileURLWithPath: game), patch: patch, radio: radio,
                    fusionFix: fusionFix, options: options)
    }
    // Known flags with neither mode are a mistyped windowless call, not a
    // window anybody asked for (a real GUI launch has no -- arguments).
    if args.contains(where: { $0.hasPrefix("--") }) {
      return .bad("Supply --build GAME_FOLDER or --snapshot OUTPUT.png.")
    }
    return .gui
  }
}
