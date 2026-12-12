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
    // A folder a killed build left two days ago is swept; a fresh one is not.
    let stale = Engine.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let fresh = Engine.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
    for d in [stale, fresh] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    defer {
      try? FileManager.default.removeItem(at: stale)
      try? FileManager.default.removeItem(at: fresh)
    }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)],
                                          ofItemAtPath: stale.path)
    let swept = try Engine.makeBuildDir()
    defer { try? FileManager.default.removeItem(at: swept) }
    guard !FileManager.default.fileExists(atPath: stale.path),
          FileManager.default.fileExists(atPath: fresh.path) else {
      throw Failure("makeBuildDir sweep: stale kept or fresh removed")
    }
    print("ok: a killed build's 2-day-old folder is swept, a fresh one is not")
    // A non-UUID folder is never swept, however old.
    let keep = Engine.work.appendingPathComponent("keep-me", isDirectory: true)
    try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: keep) }
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)],
                                          ofItemAtPath: keep.path)
    let swept2 = try Engine.makeBuildDir()
    defer { try? FileManager.default.removeItem(at: swept2) }
    guard FileManager.default.fileExists(atPath: keep.path) else {
      throw Failure("makeBuildDir sweep: a non-UUID folder was removed")
    }
    print("ok: a non-UUID folder is never swept")
    // A folder whose own date is old but which holds a fresh file (a
    // build paused mid-compile, writing into subdirectories) is kept:
    // a directory's mtime does not move when a file lands inside it.
    let live = Engine.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let liveFile = live.appendingPathComponent("obj/file.o")
    try FileManager.default.createDirectory(at: live.appendingPathComponent("obj"),
                                            withIntermediateDirectories: true)
    try "compiled".write(to: liveFile, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: live) }
    for path in [live.path, liveFile.deletingLastPathComponent().path] {
      try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)],
                                            ofItemAtPath: path)
    }
    let swept3 = try Engine.makeBuildDir()
    defer { try? FileManager.default.removeItem(at: swept3) }
    guard FileManager.default.fileExists(atPath: liveFile.path) else {
      throw Failure("makeBuildDir sweep: a folder with a fresh file inside was removed")
    }
    print("ok: a folder with a fresh file inside survives the sweep, however old the folder itself is")
    // A folder where everything inside is old is swept.
    let dead = Engine.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let deadFile = dead.appendingPathComponent("obj/file.o")
    try FileManager.default.createDirectory(at: dead.appendingPathComponent("obj"),
                                            withIntermediateDirectories: true)
    try "compiled".write(to: deadFile, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: dead) }
    for path in [dead.path, deadFile.path, deadFile.deletingLastPathComponent().path] {
      try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)],
                                            ofItemAtPath: path)
    }
    let swept4 = try Engine.makeBuildDir()
    defer { try? FileManager.default.removeItem(at: swept4) }
    guard !FileManager.default.fileExists(atPath: dead.path) else {
      throw Failure("makeBuildDir sweep: a folder with nothing fresh inside was kept")
    }
    print("ok: a folder with nothing fresh inside is swept")
  }

  final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      if claimed { return false }
      claimed = true
      return true
    }
  }

  /// The task's value, or a failure after 5 s (a hang fails, never waits).
  static func awaitValue<T>(_ task: Task<T, Never>) async throws -> T {
    let once = Once()
    return try await withCheckedThrowingContinuation { cont in
      Task {
        let value = await task.value
        if once.claim() { cont.resume(returning: value) }
      }
      Task {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if once.claim() { cont.resume(throwing: Failure("Run.run did not return within 5 s")) }
      }
    }
  }

  static func cancellation() async throws {
    let running = Task { await Run.run("/bin/sleep", ["30"]) }
    try await Task.sleep(nanoseconds: 300_000_000)
    let began = Date()
    running.cancel()
    let stopped = try await awaitValue(running)
    guard !stopped.ok, Date().timeIntervalSince(began) < 5 else {
      throw Failure("cancel during a run: status \(stopped.status) after \(Date().timeIntervalSince(began))s")
    }
    print("ok: cancel during a run stops it")
    for _ in 0..<10 {
      let task = Task { await Run.run("/bin/sleep", ["30"]) }
      task.cancel()
      let start = Date()
      let result = try await awaitValue(task)
      guard !result.ok, Date().timeIntervalSince(start) < 5 else {
        throw Failure("cancel before starting: status \(result.status) after \(Date().timeIntervalSince(start))s")
      }
    }
    print("ok: cancel before starting never runs to completion (10 of 10)")
    // The watchdog itself: a task that never lands fails at 5 s (the
    // leaked sleeper dies with this check process).
    let sleeper = Task { await Run.run("/bin/sleep", ["60"]) }
    do {
      _ = try await awaitValue(sleeper)
      throw Failure("watchdog: sleeper returned a value")
    } catch is Failure {
      print("ok: the watchdog fails a hung run at 5 s")
    }
  }

  static func args() throws {
    func bad(_ a: [String]) -> Bool {
      if case .bad = BuilderArgs.parse(a) { return true }
      return false
    }
    guard case .gui = BuilderArgs.parse([]) else { throw Failure("no arguments must open the window") }
    guard bad(["--snapshot"]), bad(["--build"]), bad(["--build", "--radio", "x"]),
          bad(["--build", "/game", "--radio"]), bad(["--build", "/game", "--fusionfix"]),
          bad(["--build", "/game", "--patch"]), bad(["--bogus"]), bad(["--build=/game"]),
          bad(["--snapshot", "/x.png", "--build", "/game"]),
          bad(["--patch", "/p.exe"]), bad(["--radio-beta"]),
          bad(["--snapshot", "/x.png", "--radio-beta"]) else {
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
