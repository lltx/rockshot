//
//  PNGRecompressor.swift
//  Rockshot
//
//  Repack the filtered scanlines of a still PNG just encoded by ImageIO.
//  Keep every other chunk (including the color profile and Retina scale) verbatim.
//

import Foundation
import zlib

nonisolated enum PNGRecompressor {
  private static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
  private static let idat = Data("IDAT".utf8)

  /// All consecutive IDAT chunks form one zlib stream. Fall back to the original
  /// on any unexpected layout, codec error or lack of savings.
  static func recompress(_ png: Data) -> Data {
    guard png.starts(with: signature) else { return png }
    var offset = png.startIndex + signature.count
    var start: Int?
    var stream = Data()
    while png.endIndex - offset >= 12 {
      let length = png[offset ..< offset + 4].reduce(0) { ($0 << 8) | Int($1) }
      guard length <= png.endIndex - offset - 12 else { return png }
      let type = png[offset + 4 ..< offset + 8]
      if type == idat {
        if start == nil { start = offset }
        stream.append(png[offset + 8 ..< offset + 8 + length])
      } else if start != nil {
        break
      } else if type.elementsEqual("acTL".utf8) {
        return png
      }
      offset += length + 12
    }
    guard let start, png.endIndex - offset >= 12,
          !stream.isEmpty, stream.count <= Int(Int32.max) else { return png }

    // Limit output to the current compressed size. A full buffer isn't a win.
    var payload = Data(count: stream.count)
    guard let count = stream.withUnsafeBytes({ source in
      payload.withUnsafeMutableBytes { target in
        reencode(source.bindMemory(to: Bytef.self), into: target.bindMemory(to: Bytef.self))
      }
    }), count < stream.count else { return png }

    let typeCRC = idat.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, 4) }
    let checksum = payload.withUnsafeBytes { crc32(typeCRC, $0.bindMemory(to: Bytef.self).baseAddress, uInt(count)) }
    var result = Data(capacity: png.count - (offset - start) + count + 12)
    result.append(png[..<start])
    withUnsafeBytes(of: UInt32(count).bigEndian) { result.append(contentsOf: $0) }
    result.append(idat)
    result.append(payload.prefix(count))
    withUnsafeBytes(of: UInt32(checksum).bigEndian) { result.append(contentsOf: $0) }
    result.append(png[offset...])
    return result
  }

  /// Stream through a fixed scratch buffer so a long scrolling screenshot never
  /// needs another full uncompressed bitmap for this pass.
  private static func reencode(
    _ input: UnsafeBufferPointer<Bytef>,
    into output: UnsafeMutableBufferPointer<Bytef>
  ) -> Int? {
    var decoder = z_stream()
    var encoder = z_stream()
    let size = Int32(MemoryLayout<z_stream>.size)
    guard inflateInit_(&decoder, ZLIB_VERSION, size) == Z_OK else { return nil }
    defer { inflateEnd(&decoder) }
    guard deflateInit_(&encoder, 5, ZLIB_VERSION, size) == Z_OK else { return nil }
    defer { deflateEnd(&encoder) }

    decoder.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
    decoder.avail_in = uInt(input.count)
    encoder.next_out = output.baseAddress
    encoder.avail_out = uInt(output.count)
    return withUnsafeTemporaryAllocation(of: Bytef.self, capacity: 64 * 1024) { scratch in
      while true {
        decoder.next_out = scratch.baseAddress
        decoder.avail_out = uInt(scratch.count)
        let status = inflate(&decoder, Z_NO_FLUSH)
        guard status == Z_OK || status == Z_STREAM_END else { return nil }

        encoder.next_in = scratch.baseAddress
        encoder.avail_in = uInt(scratch.count) - decoder.avail_out
        let finished = status == Z_STREAM_END
        if !finished, encoder.avail_in == 0 {
          continue
        }
        let result = deflate(&encoder, finished ? Z_FINISH : Z_NO_FLUSH)
        guard encoder.avail_out > 0, encoder.avail_in == 0 else { return nil }
        if finished {
          guard result == Z_STREAM_END, decoder.avail_in == 0 else { return nil }
          return Int(encoder.total_out)
        }
        guard result == Z_OK else { return nil }
      }
    }
  }
}
