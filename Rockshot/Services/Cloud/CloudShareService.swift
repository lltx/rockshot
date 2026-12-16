//
//  CloudShareService.swift
//  Rockshot
//
//  Upload-and-share used by the Quick Access card and automations: scoped file
//  access, upload, cleanup of a replaced object, and link formatting.
//

import AppKit
import Foundation

@MainActor
final class CloudShareService {
  static let shared = CloudShareService()

  var isConfigured: Bool {
    CloudManager.shared.isConfigured
  }

  func upload(fileURL: URL, replacing previous: CloudUploadLocation? = nil) async throws -> CloudUploadResult {
    let fileAccess = SandboxFileAccessManager.shared.beginAccessingURL(fileURL)
    defer { fileAccess.stop() }

    return try await CloudManager.shared.upload(fileURL: fileURL, replacing: previous)
  }

  /// Clipboard text for an uploaded file.
  nonisolated static func linkText(
    for publicURL: URL,
    fileURL: URL,
    format: AutomationLinkFormat,
    isImage: Bool = true
  ) -> String {
    let link = publicURL.absoluteString
    switch format {
    case .url:
      return link
    case .markdown:
      let alt = fileURL.deletingPathExtension().lastPathComponent
        .replacingOccurrences(of: "[", with: "\\[")
        .replacingOccurrences(of: "]", with: "\\]")
      let needsAngleBrackets = link.contains(" ") || link.contains("(") || link.contains(")")
      let target = needsAngleBrackets ? "<\(link)>" : link
      // Videos are not inline images in Markdown; link them instead.
      return isImage ? "![\(alt)](\(target))" : "[\(alt)](\(target))"
    }
  }

  /// Writes `text` as the only pasteboard item and returns the new change count.
  @discardableResult
  func copyToPasteboard(_ text: String) -> Int {
    ClipboardHelper.copyText(text)
  }
}
