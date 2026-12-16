//
//  CloudUploadPathTemplate.swift
//  Rockshot
//
//  Render the same relative object path for the settings preview and the upload.
//

import Foundation

nonisolated struct CloudUploadPathTemplate {
  static let example = "{year}{month}/{filename}.{suffix}"
  static let managedPrefix = "rockshot/"
  static let maxKeyBytes = 1024
  private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

  static func randomID() -> String {
    String((0..<12).compactMap { _ in alphabet.randomElement() })
  }

  enum Root {
    case bucket
    case expiringBucket
    case webDAV(String)
  }

  enum PathError: LocalizedError {
    case invalidVariable
    case invalidPath
    case tooLong

    var errorDescription: String? {
      switch self {
      case .invalidVariable: return L10n.PreferencesShell.uploadPathInvalidVariable
      case .invalidPath: return L10n.PreferencesShell.uploadPathInvalid
      case .tooLong: return L10n.PreferencesShell.uploadPathTooLong
      }
    }
  }

  let pattern: String
  let root: Root

  /// An empty field keeps the provider's original naming scheme.
  init?(_ raw: String?, root: Root = .bucket) {
    guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    pattern = text
    self.root = root
  }

  @MainActor
  init?(_ raw: String?, provider: CloudProviderType, bucket: String, expireTime: CloudExpireTime) {
    guard provider.supportsUploadPath else { return nil }
    if provider == .webDAV {
      self.init(raw, root: .webDAV(WebDAVCloudProvider.normalizeDirectory(bucket)))
    } else {
      self.init(raw, root: expireTime.isPermanent ? .bucket : .expiringBucket)
    }
  }

  /// The provider's directory is literal, even if it contains braces.
  var prefix: String {
    switch root {
    case .bucket: return ""
    case .expiringBucket: return pattern.hasPrefix(Self.managedPrefix) ? "" : Self.managedPrefix
    case .webDAV(let directory): return directory + "/"
    }
  }

  func preview() throws -> String { try expand(Self.variables()) }

  func render(
    fileName: String,
    contentType: String,
    date: Date = Date(),
    timeZone: TimeZone = .current,
    random: String = randomID()
  ) throws -> String {
    try expand(Self.variables(fileName: fileName, contentType: contentType, date: date, timeZone: timeZone, random: random))
  }

  /// The variables menu uses the same names and sample values as the preview.
  static func variables(
    fileName: String = "Rockshot.png",
    contentType: String = "image/png",
    date: Date = Date(),
    timeZone: TimeZone = .current,
    random: String = "a1B2c3D4e5F6"
  ) -> [(name: String, value: String)] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let suffix = (fileName as NSString).pathExtension
    return [
      ("filename", (fileName as NSString).deletingPathExtension),
      ("suffix", suffix),
      (".suffix", suffix.isEmpty ? "" : "." + suffix),
      ("mimetype", contentType),
      ("year", String(format: "%04d", calendar.component(.year, from: date))),
      ("month", String(format: "%02d", calendar.component(.month, from: date))),
      ("day", String(format: "%02d", calendar.component(.day, from: date))),
      ("hour", String(format: "%02d", calendar.component(.hour, from: date))),
      ("minute", String(format: "%02d", calendar.component(.minute, from: date))),
      ("second", String(format: "%02d", calendar.component(.second, from: date))),
      ("since_second", String(Int64(date.timeIntervalSince1970))),
      ("since_millisecond", String(Int64(date.timeIntervalSince1970 * 1000))),
      ("random", random),
    ]
  }

  private func expand(_ variables: [(name: String, value: String)]) throws -> String {
    let values = Dictionary(uniqueKeysWithValues: variables)
    // Only scan the pattern. Braces in a file name must never become new variables.
    var rest = pattern.replacingOccurrences(of: ".{suffix}", with: "{.suffix}")[...]
    var path = prefix
    while let open = rest.firstIndex(of: "{") {
      guard let close = rest.firstIndex(of: "}"), open < close,
            let value = values[String(rest[rest.index(after: open)..<close])]
      else { throw PathError.invalidVariable }
      path += rest[..<open]
      path += value
      rest = rest[rest.index(after: close)...]
    }
    guard !rest.contains("}") else { throw PathError.invalidVariable }
    path += rest

    guard !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
          path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
            !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0 != "." && $0 != ".."
          })
    else { throw PathError.invalidPath }
    if case .webDAV = root { return path }
    guard path.utf8.count <= Self.maxKeyBytes else { throw PathError.tooLong }
    return path
  }
}
