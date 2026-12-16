//
//  CloudUploadPathTemplateTests.swift
//  RockshotTests
//

import Foundation
import GRDB
import XCTest
@testable import Rockshot

final class CloudUploadPathTemplateTests: XCTestCase {
  private let instant = Date(timeIntervalSince1970: 1_704_164_645.125)
  private let zone = TimeZone(secondsFromGMT: 8 * 3600)!

  func testMonthlyFolderAndBothExtensionSpellings() throws {
    for pattern in [CloudUploadPathTemplate.example, "{year}{month}/{filename}{.suffix}"] {
      let path = try XCTUnwrap(CloudUploadPathTemplate(pattern))
      for name in ["uPic.jpg", "报告.v2.PNG", "README", "{random}.png"] {
        let key = try path.render(fileName: name, contentType: "image/png", date: instant, timeZone: zone)
        XCTAssertEqual(key, "202401/\(name)")
      }
    }
  }

  func testVariablesShareOneInstantAndRandomValuePerUpload() throws {
    let path = try XCTUnwrap(CloudUploadPathTemplate(
      "{year}-{month}-{day}/{hour}{minute}{second}/{since_second}-{since_millisecond}/{mimetype}/{suffix}/{random}-{random}"
    ))
    let key = try path.render(
      fileName: "test.mp4", contentType: "video/mp4", date: instant, timeZone: zone, random: "abcdefgh"
    )
    XCTAssertEqual(key, "2024-01-02/110405/1704164645-1704164645125/video/mp4/mp4/abcdefgh-abcdefgh")
    let random = try XCTUnwrap(CloudUploadPathTemplate("{random}{.suffix}"))
    let names = try (0..<32).map { _ in try random.render(fileName: "a.jpg", contentType: "image/jpeg") }
    XCTAssertEqual(Set(names).count, names.count)
  }

  func testRootsAndBlankSetting() throws {
    XCTAssertNil(CloudUploadPathTemplate(nil))
    XCTAssertNil(CloudUploadPathTemplate("   \n"))
    XCTAssertEqual(try config(.awsS3).uploadPath?.preview(), "images/Rockshot.png")
    XCTAssertEqual(try config(.cloudflareR2, expire: .day7).uploadPath?.preview(), "rockshot/images/Rockshot.png")
    XCTAssertEqual(
      try config(.awsS3, expire: .day1, pattern: "rockshot/{filename}{.suffix}").uploadPath?.preview(),
      "rockshot/Rockshot.png"
    )
    XCTAssertEqual(try config(.webDAV).uploadPath?.preview(), "photos/images/Rockshot.png")
    for provider in [CloudProviderType.googleDrive, .imgbb, .customHTTP] {
      XCTAssertNil(config(provider).uploadPath)
    }
  }

  func testInvalidVariablesAndUnsafeOrIncompletePathsFailBeforeUpload() throws {
    for pattern in [
      "{bad}/a.png", "{month", "a}", "{{day}}", "{day}}", "{}", "/a.png", "a//b", "a/",
      "a/./b", "a/../b", "../b", "a\\b", "a\nb", "https://cdn.test/a.png",
    ] {
      let path = try XCTUnwrap(CloudUploadPathTemplate(pattern))
      XCTAssertThrowsError(try path.preview(), pattern)
    }
    let path = try XCTUnwrap(CloudUploadPathTemplate("images/{suffix}"))
    XCTAssertThrowsError(try path.render(fileName: "README", contentType: "text/plain"))
  }

  func testLengthLimitUsesUTF8IncludingManagedPrefix() throws {
    let pattern = String(repeating: "图", count: 338) + "a"
    let path = try XCTUnwrap(CloudUploadPathTemplate(pattern, root: .expiringBucket))
    XCTAssertEqual(try path.preview().utf8.count, 1024)
    let tooLong = try XCTUnwrap(CloudUploadPathTemplate(pattern + "c", root: .expiringBucket))
    XCTAssertThrowsError(try tooLong.preview())
  }

  func testS3AndR2PutLinkDeleteAndExplicitOverwriteUseTheSameKey() async throws {
    let file = try makeFile("图 #?+%.png")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200) }
    let providers: [CloudProvider] = [
      S3CloudProvider(config: config(.awsS3), accessKey: "test", secretKey: "test", session: session),
      R2CloudProvider(config: config(.cloudflareR2), accessKey: "test", secretKey: "test", session: session),
    ]
    for provider in providers {
      let result = try await provider.upload(
        fileURL: file, contentType: "image/png", expireTime: .permanent, existingKey: nil, progress: { _ in }
      )
      XCTAssertEqual(result.key, "images/图 #?+%.png")
      let encoded = "images/%E5%9B%BE%20%23%3F%2B%25.png"
      XCTAssertEqual(result.publicURL.absoluteString, "https://cdn.example.com/base/\(encoded)")
      let put = try XCTUnwrap(session.requests.last)
      XCTAssertEqual(put.httpMethod, "PUT")
      XCTAssertEqual(put.url?.absoluteString, "https://store.example.com/photos/\(encoded)")
      try await provider.delete(key: result.key)
      XCTAssertEqual(session.requests.last?.httpMethod, "DELETE")
      XCTAssertEqual(session.requests.last?.url, put.url)
      let overwrite = try await provider.upload(
        fileURL: file, contentType: "image/png", expireTime: .permanent, existingKey: "old/a.png", progress: { _ in }
      )
      XCTAssertEqual(overwrite.key, "old/a.png")
    }
  }

  func testExpiringS3AndR2UseManagedPathForUploadLinkAndDeletion() async throws {
    let file = try makeFile("Rockshot.png")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 200) }
    let providers: [CloudProvider] = [
      S3CloudProvider(config: config(.awsS3, expire: .day7), accessKey: "test", secretKey: "test", session: session),
      R2CloudProvider(config: config(.cloudflareR2, expire: .day7), accessKey: "test", secretKey: "test", session: session),
    ]
    for provider in providers {
      let result = try await provider.upload(
        fileURL: file, contentType: "image/png", expireTime: .day7, existingKey: nil, progress: { _ in }
      )
      XCTAssertEqual(result.key, "rockshot/images/Rockshot.png")
      XCTAssertEqual(result.key, try config(provider.providerType, expire: .day7).uploadPath?.preview())
      XCTAssertEqual(result.publicURL.absoluteString, "https://cdn.example.com/base/\(result.key)")
      let put = try XCTUnwrap(session.requests.last)
      XCTAssertEqual(put.url?.path, "/photos/\(result.key)")
      try await provider.delete(key: result.key)
      XCTAssertEqual(session.requests.last?.httpMethod, "DELETE")
      XCTAssertEqual(session.requests.last?.url, put.url)
    }
  }

  func testWebDAVUsesTheSameEncodedPathForPutOverwriteLinkAndDelete() async throws {
    let file = try makeFile("报告 #?+%.v2.png")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let session = MockURLSession { _ in MockURLSession.makeResponse(statusCode: 201) }
    let settings = config(.webDAV, pattern: "图 #/{filename}{.suffix}")
    let provider = WebDAVCloudProvider(config: settings, username: "", password: "", session: session)
    let result = try await provider.upload(
      fileURL: file, contentType: "image/png", expireTime: .permanent, existingKey: nil, progress: { _ in }
    )
    XCTAssertEqual(session.requests.map(\.httpMethod), ["MKCOL", "MKCOL", "PUT"])
    XCTAssertEqual(result.key, "photos/图 #/报告 #?+%.v2.png")
    XCTAssertEqual(session.requests.map { $0.url?.path }, ["/photos", "/photos/图 #", "/\(result.key)"])
    let put = try XCTUnwrap(session.requests.last?.url)
    XCTAssertNil(put.query)
    XCTAssertNil(put.fragment)
    XCTAssertEqual(result.publicURL.host, "cdn.example.com")
    XCTAssertEqual(result.publicURL.path, "/base/\(result.key)")
    XCTAssertNil(result.publicURL.query)
    XCTAssertNil(result.publicURL.fragment)

    let other = try makeFile("other.png")
    defer { try? FileManager.default.removeItem(at: other.deletingLastPathComponent()) }
    let overwrite = try await provider.upload(
      fileURL: other, contentType: "image/png", expireTime: .permanent, existingKey: result.key, progress: { _ in }
    )
    XCTAssertEqual(overwrite.key, result.key)
    XCTAssertEqual(overwrite.publicURL, result.publicURL)
    XCTAssertEqual(session.requests.last?.url, put)
    try await provider.delete(key: result.key)
    XCTAssertEqual(session.requests.last?.httpMethod, "DELETE")
    XCTAssertEqual(session.requests.last?.url, put)
  }

  func testEncryptedArchiveKeepsTemplateAndLegacyArchiveDecodesWithoutOne() throws {
    let payload = CloudCredentialTransferPayload(configuration: config(.awsS3), accessKey: "test", secretKey: "test")
    let passphrase = "test passphrase"
    let archive = try CloudCredentialTransferService.exportArchive(payload: payload, passphrase: passphrase)
    XCTAssertEqual(try CloudCredentialTransferService.importArchive(from: archive, passphrase: passphrase), payload)
    let old = try JSONEncoder().encode(config(.awsS3, pattern: nil))
    XCTAssertNil(try JSONDecoder().decode(CloudConfiguration.self, from: old).uploadPath)
  }

  func testCleanupRequiresADifferentKeyAndTheSameDestination() throws {
    let provider = S3CloudProvider(config: config(.awsS3), accessKey: "test", secretKey: "test")
    let link = provider.generatePublicURL(for: "old/file.png")
    let previous = try XCTUnwrap(CloudUploadLocation(key: "old/file.png", publicURL: link))
    let anotherHost = try XCTUnwrap(CloudUploadLocation(
      key: "old/file.png", publicURL: URL(string: "https://other.example.com/old/file.png")
    ))
    func result(_ key: String) -> CloudUploadResult {
      CloudUploadResult(publicURL: provider.generatePublicURL(for: key), key: key, fileSize: 1, uploadedAt: Date())
    }
    XCTAssertFalse(previous.shouldDelete(after: result(previous.key), using: provider))
    XCTAssertFalse(anotherHost.shouldDelete(after: result("new/file.png"), using: provider))
    XCTAssertTrue(previous.shouldDelete(after: result("new/file.png"), using: provider))
    XCTAssertNil(CloudUploadLocation(key: previous.key, publicURL: nil))
  }

  func testOverwriteAndCleanupKeepOtherHostsAndProvidersInHistory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try DatabaseManager.openDatabase(at: directory.appendingPathComponent("test.db"))
    defer {
      try? store.dbPool.close()
      try? FileManager.default.removeItem(at: directory)
    }
    func record(host: String, provider: CloudProviderType = .awsS3) -> CloudUploadRecord {
      CloudUploadRecord(
        id: UUID(), fileName: "a.png", publicURL: URL(string: "https://\(host)/path/a.png")!,
        key: "path/a.png", fileSize: 12, uploadedAt: Date(), providerType: provider,
        expireTime: .permanent, contentType: "image/png"
      )
    }
    let first = record(host: "one.example.com")
    let other = record(host: "two.example.com")
    let otherProvider = record(host: "one.example.com", provider: .cloudflareR2)
    let replacement = record(host: "one.example.com")
    try store.dbPool.write { db in
      try first.insert(db)
      try other.insert(db)
      try otherProvider.insert(db)
      let removed = try CloudUploadHistoryStore.insert(replacement, in: db)
      XCTAssertEqual(removed, [first.id])
      XCTAssertEqual(Set(try CloudUploadRecord.fetchAll(db).map(\.id)), [other.id, otherProvider.id, replacement.id])

      let cleaned = try CloudUploadHistoryStore.removeMatching(
        key: replacement.key, providerType: replacement.providerType, publicURL: replacement.publicURL, in: db
      )
      XCTAssertEqual(cleaned, [replacement.id])
      XCTAssertEqual(Set(try CloudUploadRecord.fetchAll(db).map(\.id)), [other.id, otherProvider.id])

      // Hosts without object management can issue independent delete links for the same public URL.
      let external = record(host: "one.example.com", provider: .customHTTP)
      try external.insert(db)
      let next = record(host: "one.example.com", provider: .customHTTP)
      XCTAssertTrue(try CloudUploadHistoryStore.insert(next, in: db).isEmpty)
      XCTAssertEqual(Set(try CloudUploadRecord.fetchAll(db).map(\.id)), [other.id, otherProvider.id, external.id, next.id])
    }
  }

  private func config(
    _ provider: CloudProviderType, expire: CloudExpireTime = .permanent, pattern: String? = "images/{filename}{.suffix}"
  ) -> CloudConfiguration {
    CloudConfiguration(
      providerType: provider, bucket: "photos", region: "us-east-1", endpoint: "https://store.example.com",
      customDomain: "https://cdn.example.com/base/", expireTime: expire, uploadPathTemplate: pattern
    )
  }

  private func makeFile(_ name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try Data("test".utf8).write(to: url)
    return url
  }
}
