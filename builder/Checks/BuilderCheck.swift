// Builder plumbing that needs no game: per-build work folders, Run
// cancellation, argument parsing, and the headless not-ready exit.

import Foundation

@main
struct BuilderCheck {
  @MainActor
  static func main() async throws {
    try buildDirs()
    try await cancellation()
    try args()
    try await notReady()
    print("PASS: build folders are per-build, cancellation always lands, arguments are checked")
  }

  static func buildDirs() throws {
    let a = try Engine.makeBuildDir()
    let b = try Engine.makeBuildDir()
    defer {
      try? FileManager.default.removeItem(at: a)
      try? FileManager.default.removeItem(at: b)
    }
    guard a != b, a.deletingLastPathComponent().path == Engine.work.path,
          b.deletingLastPathComponent().path == Engine.work.path,
          FileManager.default.fileExists(atPath: a.path), FileManager.default.fileExists(atPath: b.path) else {
      throw Failure("makeBuildDir: \(a.path) and \(b.path) are not distinct folders under \(Engine.work.path)")
    }
    print("ok: each build gets its own work folder")
  }

  static func cancellation() async throws {
    let running = Task { await Run.run("/bin/sleep", ["30"]) }
    try await Task.sleep(nanoseconds: 300_000_000)
    let began = Date()
    running.cancel()
    let stopped = await running.value
    guard !stopped.ok, Date().timeIntervalSince(began) < 5 else {
      throw Failure("cancel during a run: status \(stopped.status) after \(Date().timeIntervalSince(began))s")
    }
    print("ok: cancel during a run stops it")
    for _ in 0..<10 {
      let task = Task { await Run.run("/bin/sleep", ["30"]) }
      task.cancel()
      let start = Date()
      let result = await task.value
      guard !result.ok, Date().timeIntervalSince(start) < 5 else {
        throw Failure("cancel before starting: status \(result.status) after \(Date().timeIntervalSince(start))s")
      }
    }
    print("ok: cancel before starting never launches (10 of 10)")
  }

  static func args() throws {
    func bad(_ a: [String]) -> Bool {
      if case .bad = BuilderArgs.parse(a) { return true }
      return false
    }
    guard case .gui = BuilderArgs.parse([]) else { throw Failure("no arguments must open the window") }
    guard bad(["--snapshot"]), bad(["--build"]), bad(["--build", "--radio", "x"]),
          bad(["--build", "/game", "--radio"]), bad(["--build", "/game", "--fusionfix"]) else {
      throw Failure("a flag without its value must be an error, not the GUI")
    }
    guard case .snapshot(let png) = BuilderArgs.parse(["--snapshot", "/tmp/out.png"]),
          png.path == "/tmp/out.png" else { throw Failure("snapshot path not parsed") }
    guard case .build(let game, let patch, let radio, let fusionFix, let options) =
            BuilderArgs.parse(["--build", "/game", "--patch", "/p.exe", "--radio", "/r.rpf",
                               "--radio-beta", "--radio-shared", "--fusionfix", "/f.zip"]),
          game.path == "/game", patch?.path == "/p.exe", radio?.path == "/r.rpf", fusionFix?.path == "/f.zip",
          options.beta, !options.split, !options.postCut else {
      throw Failure("build arguments not parsed")
    }
    print("ok: malformed windowless arguments are errors, well-formed ones parse")
  }

  @MainActor
  static func notReady() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("BuilderCheck-empty-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let code = await Engine.headless(game: dir, patch: nil, radio: nil, options: RadioOptions())
    guard code == 2 else { throw Failure("headless on an empty folder: exit \(code), want 2 (not ready)") }
    print("ok: headless without a game exits 2")
  }
}
