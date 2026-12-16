//
//  ScreenshotPNGCompressionTests.swift
//  RockshotTests
//

import AppKit
import ImageIO
import XCTest
@testable import Rockshot

@MainActor
final class ScreenshotPNGCompressionTests: XCTestCase {
  func testLosslessCompressionPreservesP3TransparencyAndRetinaScale() throws {
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    let context = try XCTUnwrap(CGContext(
      data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 0.6)
    context.fill(CGRect(x: 32, y: 32, width: 448, height: 448))
    let image = try XCTUnwrap(context.makeImage())
    let standard = try XCTUnwrap(AnnotateExporter.imageData(from: image, scale: 2, for: "png"))
    let compressed = try XCTUnwrap(AnnotateExporter.imageData(from: image, scale: 2, for: "png", compressPNG: true))
    XCTAssertLessThanOrEqual(compressed.count, standard.count)

    let source = try XCTUnwrap(CGImageSourceCreateWithData(compressed as CFData, nil))
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] {
      let dpi = try XCTUnwrap(properties[key] as? NSNumber)
      XCTAssertEqual(dpi.doubleValue, 144, accuracy: 0.1)
    }
    let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(decoded.width, image.width)
    XCTAssertEqual(decoded.height, image.height)
    XCTAssertEqual(decoded.colorSpace?.name, CGColorSpace.displayP3)
    XCTAssertTrue(ImageEncoderSupport.hasTransparentPixels(decoded))
    XCTAssertEqual(try pixels(compressed), try pixels(standard))
  }

  func testRecompressionHandlesMultipleIDATChunksAndFallsBackOnBrokenStream() throws {
    let image = try XCTUnwrap(TestImageFactory.texturedScrollingFrame(width: 512, height: 640, logicalYOffset: 0))
    let standard = try XCTUnwrap(ImageEncoderSupport.encodePNG(image))
    let compressed = PNGRecompressor.recompress(standard)
    XCTAssertLessThan(compressed.count, standard.count)
    XCTAssertEqual(try pixels(compressed), try pixels(standard))
    XCTAssertEqual(PNGRecompressor.recompress(compressed), compressed)

    var invalid = standard
    let idat = try XCTUnwrap(invalid.range(of: Data("IDAT".utf8)))
    invalid[idat.upperBound] = 0
    XCTAssertEqual(PNGRecompressor.recompress(invalid), invalid)
    let truncated = Data(standard.prefix(idat.upperBound + 3))
    XCTAssertEqual(PNGRecompressor.recompress(truncated), truncated)

    // APNG files declare an acTL chunk before IDAT and must be returned untouched.
    var apng = Data()
    let idatStart = idat.lowerBound - 4
    apng.append(standard[..<idatStart])
    apng.append(contentsOf: [0, 0, 0, 8])
    apng.append(Data("acTL".utf8))
    apng.append(contentsOf: [0, 0, 0, 2, 0, 0, 0, 0])
    apng.append(contentsOf: [0, 0, 0, 0])
    apng.append(standard[idatStart...])
    XCTAssertEqual(PNGRecompressor.recompress(apng), apng)
  }

  func testPNGCompressionLeavesJPEGOutputAlone() throws {
    let image = try XCTUnwrap(TestImageFactory.solidColor(width: 60, height: 40))
    let standard = try XCTUnwrap(AnnotateExporter.imageData(from: image, scale: 2, for: "jpg"))
    let enabled = try XCTUnwrap(AnnotateExporter.imageData(from: image, scale: 2, for: "jpg", compressPNG: true))
    XCTAssertEqual(enabled, standard)
  }

  func testCaptureUsesSettingAndCopiesSavedBytesToPasteboard() async throws {
    let defaults = UserDefaults.standard
    let key = PreferencesKeys.screenshotPNGCompression
    let previous = defaults.object(forKey: key)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let pasteboard = NSPasteboard.withUniqueName()
    defer {
      defaults.set(previous, forKey: key)
      try? FileManager.default.removeItem(at: directory)
      pasteboard.releaseGlobally()
    }
    let image = try XCTUnwrap(TestImageFactory.sparseTextScrollingFrame(width: 512, height: 640, logicalYOffset: 0))
    let standard = try XCTUnwrap(AnnotateExporter.imageData(from: image, scale: 2, for: "png"))
    for enabled in [false, true] {
      defaults.set(enabled, forKey: key)
      let result = await ScreenCaptureManager.shared.saveProcessedImage(
        image, to: directory, fileName: "shot", format: .png, scaleFactor: 2, emitCompletion: false
      )
      guard case .success(let url) = result else { return XCTFail("Screenshot save failed") }
      defer { CaptureInMemoryImageStore.shared.remove(for: url) }
      let saved = try Data(contentsOf: url)
      if enabled {
        XCTAssertLessThan(saved.count, standard.count)
        XCTAssertEqual(try pixels(saved), try pixels(standard))
      } else {
        XCTAssertEqual(saved, standard)
      }
      XCTAssertEqual(CaptureInMemoryImageStore.shared.entry(for: url)?.encodedData, saved)
      ClipboardHelper.copyImage(from: url, content: .imageOnly, to: pasteboard)
      XCTAssertEqual(pasteboard.data(forType: .png), saved)
    }
  }

  private func pixels(_ png: Data) throws -> Data {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return try XCTUnwrap(image.dataProvider?.data) as Data
  }
}
