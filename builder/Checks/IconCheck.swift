// Compare the Swift app icon with tools/make_ios_icon.py --mac on the same game files.
// With no arguments it only checks that damaged .wtd files throw instead of trapping.

import CoreGraphics
import Foundation
import ImageIO

@main
struct IconCheck {
  @MainActor
  static func main() async throws {
    let args = CommandLine.arguments
    if args.count == 1 {
      try damaged()
      print("PASS: damaged .wtd files throw instead of trapping")
      return
    }
    guard args.count == 3 || args.count == 4 else {
      throw Failure("Pass the game folder, the Python reference folder (out/icons), and optionally where to keep the Swift output.")
    }
    let game = URL(fileURLWithPath: args[1])
    let reference = URL(fileURLWithPath: args[2])
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    let wtd = game.appendingPathComponent("pc/textures/loadingscreens.wtd")
    let logo = try AppIcon.texture(named: "gta.dds", in: wtd)
    let referenceLogo = try rgb(reference.appendingPathComponent("loadingscreens/006_gta.dds.png"))
    var failures: [String] = []
    let texture = compare(swift: rgbOf(logo), python: referenceLogo, width: logo.width, height: logo.height)
    report("gta.dds RGB", texture)
    if texture.mean > 0.5 { failures.append("gta.dds decodes differently from Pillow") }

    let icns = try await AppIcon.make(game: game, in: work)
    if args.count == 4 {
      let keep = URL(fileURLWithPath: args[3], isDirectory: true)
      try? fm.removeItem(at: keep)
      try fm.copyItem(at: work, to: keep)
      print("Wrote the Swift icon to \(keep.path)")
    }
    let iconset = work.appendingPathComponent("AppIcon.iconset")
    for name in try fm.contentsOfDirectory(atPath: iconset.path).sorted() {
      let ours = try rgba(iconset.appendingPathComponent(name))
      let theirs = try rgba(reference.appendingPathComponent("AppIcon.iconset/\(name)"))
      let stats = compare(swift: ours.pixels, python: theirs.pixels, width: ours.width, height: ours.height, alpha: true)
      report(name, stats)
      if stats.mean > 1 { failures.append("\(name) differs from the Python icon") }
    }

    // The .icns must read back as the same iconset.
    let back = work.appendingPathComponent("roundtrip.iconset")
    let unpacked = await Run.run("/usr/bin/iconutil", ["-c", "iconset", icns.path, "-o", back.path])
    guard unpacked.ok else { throw Failure("The .icns does not read back: " + unpacked.output) }
    print("iconutil round trip: ok")
    print("AppIcon.icns: \(try Data(contentsOf: icns).count) bytes")
    guard failures.isEmpty else { throw Failure(failures.joined(separator: "; ")) }
    print("PASS: the Swift icon matches tools/make_ios_icon.py --mac")
  }

  /// Malformed .wtd files must throw (the caller keeps the default icon),
  /// never trap: every offset in texture() is checked before it indexes.
  static func damaged() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("IconCheck-damaged")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let magic: [UInt8] = [0x52, 0x53, 0x43, 0x05]
    let cases: [(String, [UInt8])] = [
      ("empty", []),
      ("13-byte header", magic + [UInt8](repeating: 0, count: 9)),
      ("header only", magic + [UInt8](repeating: 0, count: 10)),
      ("no deflate stream", magic + [UInt8](repeating: 0, count: 10) + [0x78, 0x9C]),
      ("garbage stream", magic + [UInt8](repeating: 0, count: 10) + [0x78, 0x9C, 0xFF, 0xFF, 0xFF, 0xFF]),
    ]
    for (name, bytes) in cases {
      let url = dir.appendingPathComponent("\(name).wtd")
      try Data(bytes).write(to: url)
      var threw = false
      do {
        _ = try AppIcon.texture(named: "gta.dds", in: url)
      } catch {
        threw = true
      }
      guard threw else { throw Failure("damaged case \(name): texture() did not throw") }
      print("ok: \(name) throws")
    }
  }

  struct Pixels {
    var width: Int
    var height: Int
    var pixels: [UInt8]
  }

  static func rgba(_ url: URL) throws -> Pixels {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw Failure("Could not read \(url.lastPathComponent).")
    }
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return Pixels(width: w, height: h, pixels: bytes)
  }

  static func rgb(_ url: URL) throws -> [UInt8] {
    let p = try rgba(url)
    return stride(from: 0, to: p.pixels.count, by: 4).flatMap { p.pixels[$0..<($0 + 3)] }
  }

  /// RGB premultiplied by alpha, as a premultiplied bitmap context stores it.
  static func rgbOf(_ r: AppIcon.Raster) -> [UInt8] {
    stride(from: 0, to: r.pixels.count, by: 4).flatMap { i -> [UInt8] in
      let a = Int(r.pixels[i + 3])
      return (0..<3).map { UInt8((Int(r.pixels[i + $0]) * a + 127) / 255) }
    }
  }

  struct Stats {
    var mean: Double
    var max: Int
    var over16: Double
  }

  /// Compares premultiplied-equivalent RGB; `alpha` also compares the alpha channel.
  static func compare(swift: [UInt8], python: [UInt8], width: Int, height: Int, alpha: Bool = false) -> Stats {
    let stride = alpha ? 4 : 3
    var total = 0.0, worst = 0, over = 0
    let n = width * height
    for i in 0..<n {
      for c in 0..<stride {
        let d = abs(Int(swift[i * stride + c]) - Int(python[i * stride + c]))
        total += Double(d)
        worst = max(worst, d)
        if d > 16 { over += 1 }
      }
    }
    return Stats(mean: total / Double(n * stride), max: worst, over16: Double(over) / Double(n * stride))
  }

  static func report(_ label: String, _ s: Stats) {
    print(String(format: "%@: mean %.2f, max %d, %.2f%% over 16", label, s.mean, s.max, s.over16 * 100))
  }
}
