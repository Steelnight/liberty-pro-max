// installApp: a failed copy leaves the app already installed untouched,
// and a good copy replaces it (the old one set aside, then removed).

import Foundation

@main
struct InstallCheck {
  static func main() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func app(_ name: String, _ body: String) throws -> URL {
      let url = root.appendingPathComponent(name)
      try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"),
                             withIntermediateDirectories: true)
      try body.write(to: url.appendingPathComponent("Contents/MacOS/gtaiv"),
                     atomically: true, encoding: .utf8)
      return url
    }
    func stamped(_ app: URL) -> URL { app.appendingPathComponent("Contents/MacOS") }
    func body(_ name: String) throws -> String {
      try String(contentsOf: root.appendingPathComponent(name)
        .appendingPathComponent("Contents/MacOS/gtaiv"), encoding: .utf8)
    }
    func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
      guard try condition() else { throw Failure(message) }
    }

    let dest = try app("Liberty Pro Max.app", "old")
    let staged = try app("staged.app", "new")

    // A copy that cannot happen (no staged app) leaves dest as it was.
    do {
      try installApp(staged: root.appendingPathComponent("missing.app"), dest: dest)
      throw Failure("installApp accepted a missing staged app")
    } catch is Failure {
      throw Failure("installApp accepted a missing staged app")
    } catch {
      // the copy failed, as it should
    }
    try require(body("Liberty Pro Max.app") == "old", "a failed install leaves the old app working")
    try require((try fm.contentsOfDirectory(atPath: root.path))
                  .filter { !$0.hasSuffix(".install-lock") }
                  .allSatisfy { !$0.hasPrefix(".Liberty") },
                "a failed install leaves no partial copies behind")

    // A good copy replaces it, and the set-aside old app is gone after.
    try installApp(staged: staged, dest: dest)
    try require(body("Liberty Pro Max.app") == "new", "a good install replaces the old app")
    try require((try fm.contentsOfDirectory(atPath: root.path))
                  .filter { !$0.hasSuffix(".install-lock") }
                  .allSatisfy { !$0.hasPrefix(".Liberty") },
                "a good install leaves no set-aside copies behind")

    // First install: no app at the destination yet, the staged app in an
    // unrelated folder. (The swap-failure restore path needs fault
    // injection this check's shape does not have.)
    let elsewhere = root.appendingPathComponent("elsewhere")
    try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    let stagedElsewhere = elsewhere.appendingPathComponent("staged.app")
    try fm.createDirectory(at: stamped(stagedElsewhere), withIntermediateDirectories: true)
    try "first".write(to: stamped(stagedElsewhere).appendingPathComponent("gtaiv"),
                      atomically: true, encoding: .utf8)
    let freshDest = root.appendingPathComponent("Applications/Liberty Pro Max.app")
    try fm.createDirectory(at: freshDest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try installApp(staged: stagedElsewhere, dest: freshDest)
    try require(String(contentsOf: freshDest.appendingPathComponent("Contents/MacOS/gtaiv"),
                       encoding: .utf8) == "first",
                "a first install lands where no app was")
    print("PASS: installApp keeps the old app on failure and replaces it on success")
  }
}
