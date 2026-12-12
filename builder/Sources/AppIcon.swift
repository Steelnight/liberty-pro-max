// The Mac app's icon from the game's own logo, the same as
// tools/make_ios_icon.py --mac: the IV of loadingscreens.wtd's gta.dds, its
// bevelled letters on black, on a rounded plate. Made on this Mac from the
// player's own files, so nothing of the game ships in the Builder.

import Compression
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AppIcon {
  /// Straight (not premultiplied) RGBA, 8 bits a channel.
  struct Raster {
    var width: Int
    var height: Int
    var pixels: [UInt8]
  }

  /// Writes `folder/AppIcon.iconset` and `folder/AppIcon.icns`; returns the .icns.
  static func make(game: URL, in folder: URL) async throws -> URL {
    let logo = try texture(named: "gta.dds", in: game.appendingPathComponent("pc/textures/loadingscreens.wtd"))
    let icon = try macIcon(from: logo)
    let iconset = folder.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
      for scale in [1, 2] {
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
        try writePNG(cgImage(lanczos(icon, width: points * scale, height: points * scale)),
                     to: iconset.appendingPathComponent(name))
      }
    }
    let icns = folder.appendingPathComponent("AppIcon.icns")
    let made = await Run.run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", icns.path])
    guard made.ok else { throw Failure("iconutil failed: " + made.output) }
    return icns
  }

  /// The texture `name` of a .wtd (RSC5 type 8), decoded to RGBA (DXT1, DXT3 or DXT5).
  static func texture(named name: String, in wtd: URL) throws -> Raster {
    let raw = [UInt8](try Data(contentsOf: wtd))
    // 14 bytes at least: the magic and flags read below, then the stream.
    guard raw.count >= 14, raw[0..<4] == [0x52, 0x53, 0x43, 0x05] else {
      throw Failure("\(wtd.lastPathComponent) is not a GTA IV texture dictionary.")
    }
    let flags = Int(u32(raw, 8))
    let systemSize = (flags & 0x7FF) << (((flags >> 11) & 0xF) + 8)
    // The stream has a 2-byte zlib header at 12-13; from 14 it is raw
    // deflate (Compression's .zlib). Decompression is capped: a crafted
    // stream expanding past the cap throws instead of exhausting memory.
    let data = try decompress(Array(raw[14...]), limit: 64 * 1024 * 1024, in: wtd.lastPathComponent)
    guard systemSize <= data.count else { throw Failure("\(wtd.lastPathComponent) is damaged.") }
    let system = Array(data[..<systemSize])

    // The array pointer and count read next, at 0x18 and 0x1C.
    guard system.count >= 0x1E else { throw Failure("\(wtd.lastPathComponent) is damaged.") }
    guard let array = pointer(u32(system, 0x18)), !array.graphics else {
      throw Failure("\(wtd.lastPathComponent) has no textures.")
    }
    for i in 0..<Int(u16(system, 0x1C)) {
      // Every offset into system is checked before it indexes: a damaged
      // file throws (the caller keeps the default icon), never traps.
      // Array, entry and name pointers are system (segment 5) ones; a
      // graphics-segment offset there is not a system offset.
      guard system.count >= array.offset + 4 * i + 4,
            let entry = pointer(u32(system, array.offset + 4 * i)), !entry.graphics,
            system.count >= entry.offset + 0x4C,
            let namePointer = pointer(u32(system, entry.offset + 0x14)), !namePointer.graphics else { continue }
      let t = entry.offset
      guard let texName = cString(system, at: namePointer.offset) else { continue }
      guard texName.split(separator: "/").last.map(String.init) == name else { continue }
      let format = String(decoding: system[(t + 0x20)..<(t + 0x24)], as: UTF8.self)
      guard ["DXT1", "DXT3", "DXT5"].contains(format),
            let body = pointer(u32(system, t + 0x48)), body.graphics else {
        throw Failure("\(name) is not a DXT texture.")
      }
      let width = Int(u16(system, t + 0x1C)), height = Int(u16(system, t + 0x1E))
      // A crafted entry can claim any dimensions: cap the decoded size
      // (4096x4096 RGBA) instead of allocating whatever it asks for.
      guard width * height <= 16_777_216 else { throw Failure("\(name) is damaged.") }
      let size = max(1, (width + 3) / 4) * max(1, (height + 3) / 4) * (format == "DXT1" ? 8 : 16)
      // No copy of the graphics part: the body is read out of `data`
      // at its system-adjusted offset.
      guard body.offset + size <= data.count - systemSize else { throw Failure("\(name) is damaged.") }
      return decodeDXT(data, start: systemSize + body.offset, width: width, height: height, format: format)
    }
    throw Failure("\(wtd.lastPathComponent) has no \(name).")
  }

  // MARK: - The icon

  /// The logo's IV on black, centred on a 1024 canvas at 68%, then on a
  /// rounded 824-point plate with the macOS margins.
  private static func macIcon(from logo: Raster) throws -> Raster {
    let box = (x: 280, y: 296, width: 220, height: 156)  // the IV and what surrounds it
    guard logo.width >= box.x + box.width, logo.height >= box.y + box.height else {
      throw Failure("The logo is not the expected size.")
    }
    let iv = onBlack(crop(logo, box.x, box.y, box.width, box.height))
    let (w, h) = (iv.width, iv.height)
    let bright = (0..<(w * h)).map { luma(iv, $0) > 60 }
    let opened = morph(morph(bright, w, h, dilate: false), w, h, dilate: true)  // no thin outer stroke

    var seen = [Bool](repeating: false, count: w * h)
    var keep = [Bool](repeating: false, count: w * h)
    let row = h / 2 + 5
    for x0 in 0..<w where opened[row * w + x0] && !seen[row * w + x0] {
      // The letters: components that cross the middle row at full height.
      var component = [row * w + x0]
      seen[row * w + x0] = true
      var head = 0
      while head < component.count {
        let i = component[head]
        head += 1
        let x = i % w, y = i / w
        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
          let nx = x + dx, ny = y + dy
          let j = ny * w + nx
          if nx >= 0, nx < w, ny >= 0, ny < h, opened[j], !seen[j] {
            seen[j] = true
            component.append(j)
          }
        }
      }
      let rows = component.map { $0 / w }
      if Double(rows.max()! - rows.min()!) > Double(h) * 0.5 {
        for i in component { keep[i] = true }
      }
    }
    let kept = morph(keep, w, h, dilate: true)
    let letters = kept.indices.filter { kept[$0] }
    guard !letters.isEmpty else { throw Failure("No letters found in the logo.") }
    let xs = letters.map { $0 % w }, ys = letters.map { $0 / w }
    var glyph = crop(masked(iv, kept), xs.min()!, ys.min()!, xs.max()! - xs.min()! + 1, ys.max()! - ys.min()! + 1)

    // A sliver of "auto"'s o before the I is dropped.
    let g = glyph
    let brightColumn = { (x: Int) in (0..<g.height).contains { g.pixels[($0 * g.width + x) * 4] > 40 } }
    guard let x0 = (0..<g.width).first(where: brightColumn) else { throw Failure("No letters found in the logo.") }
    let x1 = (x0..<g.width).first { !brightColumn($0) } ?? x0
    if x1 - x0 < g.width / 8 {
      glyph = crop(g, x1, 0, g.width - x1, g.height)
    }
    let ink = (0..<(glyph.width * glyph.height)).filter { luma(glyph, $0) > 20 }
    guard !ink.isEmpty else { throw Failure("No letters found in the logo.") }
    let inkX = ink.map { $0 % glyph.width }, inkY = ink.map { $0 / glyph.width }
    glyph = crop(glyph, inkX.min()!, inkY.min()!, inkX.max()! - inkX.min()! + 1, inkY.max()! - inkY.min()! + 1)

    // The letters at 68% of a 1024 canvas, centred on black.
    let size = 1024
    let gw = Int(Double(size) * 0.68)
    let gh = Int(Double(glyph.height) * Double(gw) / Double(glyph.width))
    // A tall, narrow glyph would paste at a negative offset (and resize
    // to an enormous height): damaged content, not a trap.
    guard gh <= size else { throw Failure("The letters do not fit the icon.") }
    var art = Raster(width: size, height: size, pixels: [UInt8](repeating: 0, count: size * size * 4))
    for i in stride(from: 3, to: art.pixels.count, by: 4) { art.pixels[i] = 255 }
    paste(lanczos(glyph, width: gw, height: gh), into: &art, x: (size - gw) / 2, y: (size - gh) / 2)

    // The plate: 824 points, corners of radius 185, centred. The mask is drawn 4x and reduced for a smooth edge.
    let plate = 824, radius = 185, supersample = 4
    let margin = (size - plate) / 2
    let mask = lanczos(roundedMask(side: plate * supersample, radius: radius * supersample),
                       width: plate, height: plate)
    let face = lanczos(art, width: plate, height: plate)
    var out = Raster(width: size, height: size, pixels: [UInt8](repeating: 0, count: size * size * 4))
    for y in 0..<plate {
      for x in 0..<plate {
        let s = (y * plate + x) * 4
        let d = ((y + margin) * size + x + margin) * 4
        let m = Int(mask.pixels[s])
        for c in 0..<3 { out.pixels[d + c] = UInt8((Int(face.pixels[s + c]) * m + 127) / 255) }
        out.pixels[d + 3] = UInt8(m)
      }
    }
    return out
  }

  // MARK: - Pixels

  private static func luma(_ r: Raster, _ i: Int) -> Int {
    let p = i * 4
    return (299 * Int(r.pixels[p]) + 587 * Int(r.pixels[p + 1]) + 114 * Int(r.pixels[p + 2]) + 500) / 1000
  }

  /// Alpha composited over black; the result is opaque.
  private static func onBlack(_ r: Raster) -> Raster {
    var out = r
    for i in stride(from: 0, to: out.pixels.count, by: 4) {
      let a = Int(out.pixels[i + 3])
      for c in 0..<3 { out.pixels[i + c] = UInt8((Int(out.pixels[i + c]) * a + 127) / 255) }
      out.pixels[i + 3] = 255
    }
    return out
  }

  private static func masked(_ r: Raster, _ mask: [Bool]) -> Raster {
    var out = r
    for i in 0..<mask.count where !mask[i] {
      for c in 0..<3 { out.pixels[i * 4 + c] = 0 }
    }
    return out
  }

  private static func crop(_ r: Raster, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Raster {
    var pixels = [UInt8]()
    pixels.reserveCapacity(w * h * 4)
    for row in y..<(y + h) {
      let start = (row * r.width + x) * 4
      pixels += r.pixels[start..<(start + w * 4)]
    }
    return Raster(width: w, height: h, pixels: pixels)
  }

  /// A 3x3 erosion or dilation, edges repeated (as Pillow's MinFilter and MaxFilter).
  private static func morph(_ m: [Bool], _ w: Int, _ h: Int, dilate: Bool) -> [Bool] {
    var out = m
    for y in 0..<h {
      for x in 0..<w {
        var v = !dilate
        for dy in -1...1 {
          for dx in -1...1 {
            let s = m[min(max(y + dy, 0), h - 1) * w + min(max(x + dx, 0), w - 1)]
            v = dilate ? (v || s) : (v && s)
          }
        }
        out[y * w + x] = v
      }
    }
    return out
  }

  private static func cgImage(_ r: Raster) -> CGImage {
    CGImage(width: r.width, height: r.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: r.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: CGDataProvider(data: Data(r.pixels) as CFData)!,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
  }

  /// Pillow's Image.LANCZOS resize: a separable 3-lobe filter on premultiplied colour, widened when shrinking.
  private static func lanczos(_ r: Raster, width: Int, height: Int) -> Raster {
    let across = lanczosWeights(from: r.width, to: width)
    let down = lanczosWeights(from: r.height, to: height)
    var mid = [Float](repeating: 0, count: width * r.height * 4)
    for y in 0..<r.height {
      for x in 0..<width {
        let (start, w) = across[x]
        for (j, wt) in w.enumerated() {
          let s = (y * r.width + start + j) * 4
          let a = Double(r.pixels[s + 3]) / 255
          let m = (y * width + x) * 4
          for c in 0..<3 { mid[m + c] += Float(wt * Double(r.pixels[s + c]) * a) }
          mid[m + 3] += Float(wt * Double(r.pixels[s + 3]))
        }
      }
    }
    var out = Raster(width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height * 4))
    for y in 0..<height {
      let (start, w) = down[y]
      for x in 0..<width {
        var sum = [0.0, 0.0, 0.0, 0.0]
        for (j, wt) in w.enumerated() {
          let s = ((start + j) * width + x) * 4
          for k in 0..<4 { sum[k] += wt * Double(mid[s + k]) }
        }
        let o = (y * width + x) * 4
        let a = sum[3]
        for c in 0..<3 { out.pixels[o + c] = a > 0 ? clamp(sum[c] * 255 / a) : 0 }
        out.pixels[o + 3] = clamp(a)
      }
    }
    return out
  }

  /// For each output index: the first input index it reads and the normalised weights.
  private static func lanczosWeights(from input: Int, to output: Int) -> [(Int, [Double])] {
    let scale = Double(input) / Double(output)
    let filter = max(scale, 1)
    let support = 3 * filter
    return (0..<output).map { i in
      let centre = (Double(i) + 0.5) * scale
      let first = max(Int(centre - support + 0.5), 0)
      let last = min(Int(centre + support + 0.5), input)
      let w = (first..<last).map { lanczos3((Double($0) - centre + 0.5) / filter) }
      let total = w.reduce(0, +)
      return (first, w.map { $0 / total })
    }
  }

  private static func lanczos3(_ x: Double) -> Double {
    guard abs(x) < 3 else { return 0 }
    if x == 0 { return 1 }
    let px = Double.pi * x
    return sin(px) / px * sin(px / 3) / (px / 3)
  }

  private static func clamp(_ v: Double) -> UInt8 {
    UInt8(min(max(v.rounded(), 0), 255))
  }

  /// A white rounded square on black, as ImageDraw.rounded_rectangle draws it.
  private static func roundedMask(side: Int, radius: Int) -> Raster {
    let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side),
                       cornerWidth: CGFloat(radius), cornerHeight: CGFloat(radius), transform: nil))
    ctx.fillPath()
    let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var pixels = [UInt8](repeating: 255, count: side * side * 4)
    for y in 0..<side {
      for x in 0..<side {
        let v = bytes[y * ctx.bytesPerRow + x]
        for c in 0..<3 { pixels[(y * side + x) * 4 + c] = v }
      }
    }
    return Raster(width: side, height: side, pixels: pixels)
  }

  private static func paste(_ src: Raster, into dst: inout Raster, x: Int, y: Int) {
    for row in 0..<src.height {
      let s = row * src.width * 4
      let d = ((y + row) * dst.width + x) * 4
      dst.pixels.replaceSubrange(d..<(d + src.width * 4), with: src.pixels[s..<(s + src.width * 4)])
    }
  }

  private static func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
      throw Failure("Could not write \(url.lastPathComponent).")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw Failure("Could not write \(url.lastPathComponent).") }
  }

  // MARK: - .wtd and DXT

  /// Raw-deflate decompression, streamed in chunks and capped at `limit`
  /// bytes of output: a stream expanding past it fails (the caller keeps
  /// the default icon) instead of expanding unbounded in memory.
  private static func decompress(_ src: [UInt8], limit: Int, in file: String) throws -> [UInt8] {
    guard !src.isEmpty else { throw Failure("\(file) is damaged.") }
    let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { dummy.deallocate() }
    var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: dummy, src_size: 0, state: nil)
    guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        == COMPRESSION_STATUS_OK else {
      throw Failure("\(file) is damaged.")
    }
    var out: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    var failed = false
    src.withUnsafeBufferPointer { s in
      stream.src_ptr = s.baseAddress!
      stream.src_size = s.count
      chunk.withUnsafeMutableBufferPointer { c in
        while !failed {
          stream.dst_ptr = c.baseAddress!
          stream.dst_size = c.count
          let srcBefore = stream.src_size
          let dstBefore = stream.dst_size
          let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
          let produced = dstBefore - stream.dst_size
          if produced > 0 {
            if out.count + produced > limit {
              failed = true
            } else {
              out.append(contentsOf: UnsafeBufferPointer(start: c.baseAddress, count: produced))
            }
          }
          if status == COMPRESSION_STATUS_END { break }
          if status != COMPRESSION_STATUS_OK || (produced == 0 && stream.src_size == srcBefore) {
            failed = true
          }
        }
      }
    }
    compression_stream_destroy(&stream)
    guard !failed else { throw Failure("\(file) is damaged.") }
    return out
  }

  // Callers bound-check `o` first (texture() above, decodeDXT's size guard).
  private static func u16(_ b: [UInt8], _ o: Int) -> UInt16 {
    UInt16(b[o]) | UInt16(b[o + 1]) << 8
  }

  private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
    (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * $1) }
  }

  /// A resource pointer: segment 5 is the system part, 6 the graphics part.
  private static func pointer(_ v: UInt32) -> (graphics: Bool, offset: Int)? {
    switch v >> 28 {
    case 5: return (false, Int(v & 0x0FFF_FFFF))
    case 6: return (true, Int(v & 0x0FFF_FFFF))
    default: return nil
    }
  }

  private static func cString(_ b: [UInt8], at o: Int) -> String? {
    guard o >= 0, o < b.count else { return nil }
    let end = b[o...].firstIndex(of: 0) ?? b.count
    return String(decoding: b[o..<end], as: UTF8.self)
  }

  /// BC1, BC2 and BC3 blocks, as DDS stores them, decoded to straight RGBA.
  private static func decodeDXT(_ d: [UInt8], start: Int, width: Int, height: Int, format: String) -> Raster {
    let blocksWide = max(1, (width + 3) / 4), blocksHigh = max(1, (height + 3) / 4)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for by in 0..<blocksHigh {
      for bx in 0..<blocksWide {
        let b = start + (by * blocksWide + bx) * (format == "DXT1" ? 8 : 16)
        let c = format == "DXT1" ? b : b + 8  // the colour block
        let c0 = Int(u16(d, c)), c1 = Int(u16(d, c + 2))
        let rgb565 = { (v: Int) in
          [(v >> 11 & 31) * 255 / 31, (v >> 5 & 63) * 255 / 63, (v & 31) * 255 / 31]
        }
        // BC1 with c0 <= c1 has three colours, the last transparent; BC2 and BC3 always four.
        let fourColours = format != "DXT1" || c0 > c1
        var palette: [[Int]] = [rgb565(c0), rgb565(c1)]
        if fourColours {
          palette.append((0..<3).map { (2 * rgb565(c0)[$0] + rgb565(c1)[$0] + 1) / 3 })
          palette.append((0..<3).map { (rgb565(c0)[$0] + 2 * rgb565(c1)[$0] + 1) / 3 })
        } else {
          palette.append((0..<3).map { (rgb565(c0)[$0] + rgb565(c1)[$0]) / 2 })
          palette.append([0, 0, 0])
        }
        let indices = u32(d, c + 4)
        // BC3 alpha: 8 values from two endpoints; BC2 alpha: 4 bits a pixel.
        var alphaPalette = [Int](repeating: 255, count: 8)
        var alphaBits: UInt64 = 0
        if format == "DXT5" {
          let a0 = Int(d[b]), a1 = Int(d[b + 1])
          alphaPalette = [a0, a1]
          if a0 > a1 {
            alphaPalette += (1...6).map { ((7 - $0) * a0 + $0 * a1) / 7 }
          } else {
            alphaPalette += (1...4).map { ((5 - $0) * a0 + $0 * a1) / 5 } + [0, 255]
          }
          alphaBits = (0..<6).reduce(UInt64(0)) { $0 | UInt64(d[b + 2 + $1]) << (8 * $1) }
        }
        for p in 0..<16 {
          let x = bx * 4 + p % 4, y = by * 4 + p / 4
          guard x < width, y < height else { continue }
          let index = Int(indices >> (2 * p)) & 3
          var alpha = 255
          if format == "DXT5" {
            alpha = alphaPalette[Int(alphaBits >> (3 * p)) & 7]
          } else if format == "DXT3" {
            let nibble = Int(d[b + p / 2] >> (4 * (p % 2))) & 15
            alpha = nibble * 17
          } else if !fourColours && index == 3 {
            alpha = 0
          }
          let o = (y * width + x) * 4
          for k in 0..<3 { pixels[o + k] = UInt8(palette[index][k]) }
          pixels[o + 3] = UInt8(alpha)
        }
      }
    }
    return Raster(width: width, height: height, pixels: pixels)
  }
}
