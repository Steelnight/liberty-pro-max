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

  // A zlib stream of one stored (uncompressed) block, as texture() reads:
  // header 2 bytes, LEN/NLEN, the payload, then Adler-32 big-endian.
  static func zlibStored(_ payload: [UInt8]) -> [UInt8] {
    var out: [UInt8] = [0x78, 0x9C, 0x01, UInt8(payload.count & 0xFF), UInt8((payload.count >> 8) & 0xFF)]
    let nlen = ~UInt16(payload.count)
    out += [UInt8(nlen & 0xFF), UInt8((nlen >> 8) & 0xFF)]
    out += payload
    var a: UInt32 = 1, b: UInt32 = 0
    for byte in payload {
      a = (a + UInt32(byte)) % 65521
      b = (b + a) % 65521
    }
    let adler = (b << 16) | a
    out += [UInt8((adler >> 24) & 0xFF), UInt8((adler >> 16) & 0xFF), UInt8((adler >> 8) & 0xFF),
            UInt8(adler & 0xFF)]
    return out
  }

  // A .wtd: magic, flags at 8 (system size = field << 8), then the stream.
  static func wtd(system: [UInt8], graphics: [UInt8]) -> [UInt8] {
    precondition(system.count % 256 == 0)
    let field = system.count / 256
    var out: [UInt8] = [0x52, 0x53, 0x43, 0x05, 0, 0, 0, 0,
                        UInt8(field & 0xFF), UInt8((field >> 8) & 0xFF), 0, 0, 0, 0]
    out += zlibStored(system + graphics)
    return out
  }

  static func system(_ edits: [(Int, [UInt8])], size: Int = 256) -> [UInt8] {
    var s = [UInt8](repeating: 0, count: size)
    for (at, bytes) in edits { s.replaceSubrange(at..<(at + bytes.count), with: bytes) }
    return s
  }

  // One DXT1 entry at 0x40 named by the string at `namePtr`, 8x8, body at
  // graphics offset 0 -- valid except for whatever the caller varies.
  static func entrySystem(namePtr: UInt32) -> [UInt8] {
    system([
      (0x18, u32le(0x5000_0040)), (0x1C, u16le(1)),
      (0x40, u32le(0x5000_0040)), (0x54, u32le(namePtr)),
      (0x5C, u16le(8)), (0x5E, u16le(8)),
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
