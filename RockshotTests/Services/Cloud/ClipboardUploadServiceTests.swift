//
//  ClipboardUploadServiceTests.swift
//  RockshotTests
//

import AppKit
import XCTest
@testable import Rockshot

@MainActor
final class ClipboardUploadServiceTests: XCTestCase {
  private var board: NSPasteboard!
  private var directory: URL!
  private let link = URL(string: "https://example.test/shared")!

  override func setUpWithError() throws {
    board = NSPasteboard.withUniqueName()
    board.clearContents()
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    board.releaseGlobally()
    try FileManager.default.removeItem(at: directory)
  }

  func testBitmapIsUploadedAsTemporaryPNGAndReplacedWithLink() async throws {
    let png = AutomationTestImages.png(width: 12, height: 8)
    XCTAssertTrue(board.setData(png, forType: .png))
    var uploaded: URL?
    let result = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { file in
      uploaded = file
      XCTAssertEqual(file.pathExtension, "png")
      XCTAssertEqual(NSBitmapImageRep(data: try Data(contentsOf: file))?.pixelsWide, 12)
      return link
    }
    XCTAssertEqual(result, .copied)
    XCTAssertEqual(board.string(forType: .string), link.absoluteString)
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(uploaded).path))
  }

  func testFileURLsWinOverPreviewAndLinksFollowClipboardOrder() async throws {
    let files = ["z.pdf", "a.zip"].map { directory.appendingPathComponent($0) }
    for file in files { try Data([1, 2, 3]).write(to: file) }
    XCTAssertTrue(board.writeObjects(files.map { $0 as NSURL }))
    board.addTypes([.png], owner: nil)
    board.setData(AutomationTestImages.png(width: 2, height: 2), forType: .png)
    var uploaded: [URL] = []
    let result = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { file in
      uploaded.append(file)
      return link.appendingPathComponent(file.lastPathComponent)
    }
    XCTAssertEqual(result, .copied)
    XCTAssertEqual(uploaded.map(\.path), files.map { $0.resolvingSymlinksInPath().path })
    XCTAssertEqual(board.string(forType: .string), "https://example.test/shared/z.pdf\nhttps://example.test/shared/a.zip")
    for file in files { XCTAssertEqual(try Data(contentsOf: file), Data([1, 2, 3])) }
  }

  func testSymlinkToRegularFileUploadsResolvedTargetWhileSymlinkToFolderIsSkipped() async throws {
    let realFile = directory.appendingPathComponent("real.txt")
    try Data([7, 8, 9]).write(to: realFile)
    let fileLink = directory.appendingPathComponent("alias.txt")
    try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: realFile)

    XCTAssertTrue(board.writeObjects([fileLink as NSURL]))
    var uploaded: [URL] = []
    let result = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { file in
      uploaded.append(file)
      return link
    }
    XCTAssertEqual(result, .copied)
    XCTAssertEqual(uploaded.map(\.path), [realFile.resolvingSymlinksInPath().path])

    let subfolder = directory.appendingPathComponent("sub", isDirectory: true)
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
    let folderLink = directory.appendingPathComponent("alias-dir")
    try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: subfolder)
    board.clearContents()
    XCTAssertTrue(board.writeObjects([folderLink as NSURL]))
    let folderResult = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { _ in
      XCTFail("Symlink to folder must not upload")
      return link
    }
    XCTAssertEqual(folderResult, .unsupported)
  }

  func testFailureKeepsOriginalBitmapAndRemovesTemporaryFile() async throws {
    let data = AutomationTestImages.png(width: 4, height: 4)
    board.setData(data, forType: .png)
    let count = board.changeCount
    var uploaded: URL?
    do {
      _ = try await ClipboardUploadService.upload(from: board, changeCount: count) { file in
        uploaded = file
        throw CloudError.invalidResponse
      }
      XCTFail("Expected the upload error")
    } catch CloudError.invalidResponse {}
    XCTAssertEqual(board.changeCount, count)
    XCTAssertEqual(board.data(forType: .png), data)
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(uploaded).path))
  }

  func testPartialFailureContinuesRemainingFilesKeepsClipboardAndReportsReason() async throws {
    let files = ["1.txt", "2.txt", "3.txt"].map { directory.appendingPathComponent($0) }
    for file in files { try Data([1]).write(to: file) }
    XCTAssertTrue(board.writeObjects(files.map { $0 as NSURL }))
    let count = board.changeCount
    let result = try await ClipboardUploadService.upload(from: board, changeCount: count) { file in
      if file.lastPathComponent == "2.txt" { throw CloudError.invalidResponse }
      return link.appendingPathComponent(file.lastPathComponent)
    }
    XCTAssertEqual(
      result,
      .offerCopy(
        links: "https://example.test/shared/1.txt\nhttps://example.test/shared/3.txt",
        partial: true,
        failureReason: CloudError.invalidResponse.localizedDescription
      )
    )
    XCTAssertEqual(board.changeCount, count)
  }

  func testMissingFileWithPreviewDoesNotFallBackToIconAndReportsError() async throws {
    let missing = directory.appendingPathComponent("deleted.pdf")
    try Data([1]).write(to: missing)
    XCTAssertTrue(board.writeObjects([missing as NSURL]))
    board.addTypes([.png], owner: nil)
    board.setData(AutomationTestImages.png(width: 2, height: 2), forType: .png)
    try FileManager.default.removeItem(at: missing)

    do {
      _ = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { _ in
        XCTFail("Missing file must not fall back to uploading preview image")
        return link
      }
      XCTFail("Expected file-not-found error")
    } catch {
      XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
    }
  }

  func testReadFailureUnderAskPermissionReportsPermissionDenied() async throws {
    board.setData(Data([0, 1, 2, 3]), forType: .png)
    let result = try await ClipboardUploadService.upload(
      from: board,
      changeCount: board.changeCount,
      access: { _ in .ask }
    ) { _ in
      XCTFail("No upload expected when pasteboard read is denied")
      return link
    }
    XCTAssertEqual(result, .permissionDenied)
  }

  func testCopyDuringUploadPreservesNewContentAndOffersLink() async throws {
    board.setData(AutomationTestImages.png(width: 4, height: 4), forType: .png)
    let result = try await ClipboardUploadService.upload(from: board, changeCount: board.changeCount) { _ in
      board.clearContents()
      board.setString("new content", forType: .string)
      return link
    }
    XCTAssertEqual(result, .offerCopy(links: link.absoluteString, partial: false))
    XCTAssertEqual(board.string(forType: .string), "new content")
  }

  func testNeverUploadsEmptyTextFolderPrivateOrReplacedContent() async throws {
    func checkSkipped(_ count: Int) async throws {
      let result = try await ClipboardUploadService.upload(from: board, changeCount: count) { _ in
        XCTFail("No upload expected")
        return link
      }
      XCTAssertEqual(result, .unsupported)
    }

    try await checkSkipped(board.changeCount)
    board.setString("file:///tmp/example.pdf", forType: .string)
    try await checkSkipped(board.changeCount)
    board.clearContents()
    board.writeObjects([directory as NSURL])
    board.addTypes([.png], owner: nil)
    board.setData(AutomationTestImages.png(width: 2, height: 2), forType: .png)
    try await checkSkipped(board.changeCount)
    board.clearContents()
    let regularFile = directory.appendingPathComponent("ok.txt")
    try Data([1]).write(to: regularFile)
    board.writeObjects([regularFile as NSURL, directory as NSURL])
    try await checkSkipped(board.changeCount)
    board.clearContents()
    let remote = NSPasteboardItem()
    remote.setData(Data(), forType: NSPasteboard.PasteboardType("com.apple.is-remote-clipboard"))
    remote.setData(AutomationTestImages.png(width: 4, height: 4), forType: .png)
    board.writeObjects([remote])
    try await checkSkipped(board.changeCount)
    board.clearContents()
    let hidden = NSPasteboardItem()
    hidden.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    hidden.setData(AutomationTestImages.png(width: 4, height: 4), forType: .png)
    board.writeObjects([hidden])
    let previous = board.changeCount
    try await checkSkipped(previous)
    board.clearContents()
    board.setData(AutomationTestImages.png(width: 4, height: 4), forType: .png)
    try await checkSkipped(previous)
  }
}
