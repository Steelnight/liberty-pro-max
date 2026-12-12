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
      try await damaged()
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
  static func damaged() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("IconCheck-damaged")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let magic: [UInt8] = [0x52, 0x53, 0x43, 0x05]
    // A deflate bomb: a small raw-deflate stream (NSData's .zlib is raw
    // deflate, as texture() reads from offset 14) expanding to one byte
    // past the 64 MiB decompression cap.
    let bomb = [UInt8](try (Data(repeating: 0, count: 64 * 1024 * 1024 + 1) as NSData)
      .compressed(using: .zlib) as Data)
    var cases: [(String, [UInt8])] = [
      ("empty", []),
      ("13-byte header", magic + [UInt8](repeating: 0, count: 9)),
      ("header only", magic + [UInt8](repeating: 0, count: 10)),
      ("no deflate stream", magic + [UInt8](repeating: 0, count: 10) + [0x78, 0x9C]),
      ("garbage stream", magic + [UInt8](repeating: 0, count: 10) + [0x78, 0x9C, 0xFF, 0xFF, 0xFF, 0xFF]),
    ]
    // Valid zlib streams reaching the deeper guards in texture(): a tiny
    // system, offsets at or past the end, a name pointer out of range, a
    // body past the graphics, and a name pointer in the wrong segment.
    cases += [
      ("system size zero", wtd(system: [], graphics: [UInt8](repeating: 0, count: 16))),
      ("array at end, count two",
       wtd(system: system([(0x18, u32le(0x5000_00FC)), (0x1C, u16le(2))]), graphics: [])),
      ("entry near end",
       wtd(system: system([(0x18, u32le(0x5000_0040)), (0x1C, u16le(1)), (0x40, u32le(0x5000_00F0))]), graphics: [])),
      ("name pointer out of range",
       wtd(system: system([(0x18, u32le(0x5000_0040)), (0x1C, u16le(1)), (0x40, u32le(0x5000_0040)),
                           (0x54, u32le(0x5000_270F))]), graphics: [])),
      ("body past graphics", wtd(system: entrySystem(namePtr: 0x5000_0100), graphics: [])),
      ("name in graphics segment",
       wtd(system: entrySystem(namePtr: 0x6000_0100), graphics: [UInt8](repeating: 0, count: 32))),
      ("entry in graphics segment",
       wtd(system: entrySystem(namePtr: 0x5000_0100, entryPtr: 0x6000_0040),
           graphics: [UInt8](repeating: 0, count: 32))),
      ("array in graphics segment",
       wtd(system: entrySystem(namePtr: 0x5000_0100, arrayPtr: 0x6000_0040),
           graphics: [UInt8](repeating: 0, count: 32))),
      // 8192x2052 DXT1 with its full 8.4 MB of graphics: only the pixel
      // cap rejects it (without the cap it would decode).
      ("dimensions over the cap",
       wtd(system: entrySystem(namePtr: 0x5000_0100, w: 8192, h: 2052),
           graphics: [UInt8](repeating: 0, count: 2048 * 513 * 8))),
      // Only the output cap rejects it: the file is small, the expansion huge.
      ("decompression bomb",
       magic + [UInt8](repeating: 0, count: 8) + [0x78, 0x9C] + bomb),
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

    // A tall, narrow leader glyph in otherwise valid content: scaling it
    // to the plate's width makes it far taller than the canvas, so
    // make() must throw (keeping the default icon), not trap in paste.
    let game = dir.appendingPathComponent("TallNarrowGame", isDirectory: true)
    let texDir = game.appendingPathComponent("pc/textures", isDirectory: true)
    try fm.createDirectory(at: texDir, withIntermediateDirectories: true)
    try Data(tallNarrowWtd()).write(to: texDir.appendingPathComponent("loadingscreens.wtd"))
    var threw = false
    do {
      _ = try await AppIcon.make(game: game, in: dir.appendingPathComponent("TallNarrowOut"))
    } catch {
      threw = true
    }
    guard threw else { throw Failure("tall narrow glyph: make() did not throw") }
    print("ok: tall narrow glyph throws")
  }

  // A 512x512 DXT1 logo, black except a white vertical bar 4 pixels wide
  // and 112 tall inside the IV box (x 380-383, y 316-427): the glyph the
  // icon pipeline keeps is that tall, narrow bar.
  static func tallNarrowWtd() -> [UInt8] {
    var graphics = [UInt8](repeating: 0, count: 128 * 128 * 8)
    for by in 0..<128 {
      for bx in 0..<128 {
        let b = (by * 128 + bx) * 8
        graphics[b] = 0xFF; graphics[b + 1] = 0xFF  // colour 0 white, colour 1 black
        var indices: UInt32 = 0
        for p in 0..<16 {
          let x = bx * 4 + p % 4, y = by * 4 + p / 4
          let white = x >= 380 && x < 384 && y >= 316 && y < 428
          if !white { indices |= 1 << (2 * p) }  // index 1 (black); white is index 0
        }
        for k in 0..<4 { graphics[b + 4 + k] = UInt8((indices >> (8 * k)) & 0xFF) }
      }
    }
    return wtd(system: entrySystem(namePtr: 0x5000_0100, w: 512, h: 512), graphics: graphics)
  }

  // Raw deflate stored blocks, as texture() reads them from offset 14
  // (the file's own 2-byte zlib header at 12-13 is skipped by that offset,
  // and Apple's .zlib wants the raw stream): per block LEN/NLEN + payload,
  // the last block marked final.
  static func zlibRaw(_ payload: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    if payload.isEmpty {
      out += [0x01, 0, 0, 0xFF, 0xFF]
    } else {
      var at = 0
      while at < payload.count {
        let n = min(65535, payload.count - at)
        out.append(at + n == payload.count ? 0x01 : 0x00)
        let len = UInt16(n), nlen = ~len
        out += [UInt8(len & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(nlen & 0xFF), UInt8((nlen >> 8) & 0xFF)]
        out += payload[at..<(at + n)]
        at += n
      }
    }
    return out
  }

  // A .wtd: magic, flags at 8 (system size = field << 8), the zlib header
  // at 12-13, then the raw deflate stream at 14.
  static func wtd(system: [UInt8], graphics: [UInt8]) -> [UInt8] {
    precondition(system.count % 256 == 0)
    let field = system.count / 256
    var out: [UInt8] = [0x52, 0x53, 0x43, 0x05, 0, 0, 0, 0,
                        UInt8(field & 0xFF), UInt8((field >> 8) & 0xFF), 0, 0, 0x78, 0x9C]
    out += zlibRaw(system + graphics)
    return out
  }

  static func system(_ edits: [(Int, [UInt8])], size: Int = 256) -> [UInt8] {
    var s = [UInt8](repeating: 0, count: size)
    for (at, bytes) in edits { s.replaceSubrange(at..<(at + bytes.count), with: bytes) }
    return s
  }

  // One DXT1 entry at 0x40 named by the string at `namePtr`, body at
  // graphics offset 0 -- valid except for whatever the caller varies.
  static func entrySystem(namePtr: UInt32, w: UInt16 = 8, h: UInt16 = 8,
                          entryPtr: UInt32 = 0x5000_0040, arrayPtr: UInt32 = 0x5000_0040) -> [UInt8] {
    system([
      (0x18, u32le(arrayPtr)), (0x1C, u16le(1)),
      (0x40, u32le(entryPtr)), (0x54, u32le(namePtr)),
      (0x5C, u16le(w)), (0x5E, u16le(h)),
      (0x60, [0x44, 0x58, 0x54, 0x31]),
      (0x88, u32le(0x6000_0000)),
      (0x100, [0x67, 0x74, 0x61, 0x2E, 0x64, 0x64, 0x73, 0x00]),
    ], size: 512)
  }

  static func u16le(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }

  static func u32le(_ v: UInt32) -> [UInt8] {
    [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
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
