//
//  ClipboardUploadService.swift
//  Rockshot
//
//  Uploads only the image or local files copied when the user presses the shortcut.
//

import AppKit

@MainActor
final class ClipboardUploadService {
  static let shared = ClipboardUploadService()

  enum Outcome: Equatable {
    case unsupported
    case permissionDenied
    case copied
    case offerCopy(links: String, partial: Bool, failureReason: String? = nil)
  }

  private var isUploading = false

  func uploadFromClipboard() {
    guard !isUploading else { return }
    let toast = AppToastManager.shared
    guard CloudShareService.shared.isConfigured else {
      toast.show(
        message: L10n.CloudOperation.notConfigured, style: .warning,
        actionTitle: L10n.Common.openSettings,
        action: { PreferencesWindowController.shared.show(tab: .cloud) }
      )
      return
    }
    guard ClipboardAccess.current() != .denied else {
      toast.show(
        message: L10n.RockshotSetup.clipboardAllow, style: .warning,
        actionTitle: L10n.Common.openSettings, action: { ClipboardAccess.openSettings() }
      )
      return
    }

    let pasteboard = NSPasteboard.general
    let changeCount = pasteboard.changeCount
    isUploading = true
    Task {
      defer { isUploading = false }
      do {
        let outcome = try await Self.upload(from: pasteboard, changeCount: changeCount) { file in
          toast.show(
            message: L10n.PreferencesHistory.uploadingToCloud, style: .info,
            duration: nil, variant: .compact, iconMode: .spinner
          )
          return try await CloudShareService.shared.upload(fileURL: file).publicURL
        }
        switch outcome {
        case .unsupported:
          toast.show(message: L10n.CloudOperation.clipboardUploadEmpty, style: .warning)
        case .permissionDenied:
          toast.show(
            message: L10n.RockshotSetup.clipboardAllow, style: .warning,
            actionTitle: L10n.Common.openSettings, action: { ClipboardAccess.openSettings() }
          )
        case .copied:
          SoundManager.playCopy()
          toast.show(message: L10n.PreferencesHistory.uploadedToCloudAndCopiedLink, style: .success, variant: .compact)
        case .offerCopy(let links, let partial, let failureReason):
          let message: String
          if partial, let failureReason, !failureReason.isEmpty {
            message = "\(L10n.CloudOperation.clipboardUploadPartial) \(failureReason)"
          } else {
            message = partial ? L10n.CloudOperation.clipboardUploadPartial : L10n.CloudOperation.clipboardUploadReady
          }
          toast.show(
            message: message,
            style: partial ? .warning : .success, duration: 7,
            actionTitle: L10n.PreferencesCloudHistory.copyLink,
            action: { ClipboardHelper.copyText(links) }
          )
        }
      } catch {
        toast.show(message: error.localizedDescription, style: .error)
      }
    }
  }

  static func upload(
    from pasteboard: NSPasteboard,
    changeCount: Int,
    access: (NSPasteboard) -> ClipboardReadAccess = ClipboardAccess.current,
    uploadFile: (URL) async throws -> URL
  ) async throws -> Outcome {
    guard pasteboard.changeCount == changeCount,
          let types = pasteboard.types,
          !AutomationClipboardWatcher.containsRemoteClipboard(types),
          AutomationClipboardWatcher.privateTypes.isDisjoint(with: types) else { return .unsupported }

    let files: [URL]
    var temporaryImage: URL?
    defer {
      if let temporaryImage { try? FileManager.default.removeItem(at: temporaryImage) }
    }

    // Finder also advertises a TIFF icon. Never upload it instead of a missing file or a folder.
    if types.contains(.fileURL) {
      guard let urls = pasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
      ) as? [URL], !urls.isEmpty else {
        return access(pasteboard) == .allowed ? .unsupported : .permissionDenied
      }
      // A copied file can be on a mounted drive or a symlink. Resolve and check away from the UI thread.
      let resolved: [URL]? = try await Task.detached(priority: .userInitiated) {
        var targets: [URL] = []
        targets.reserveCapacity(urls.count)
        for url in urls {
          guard url.isFileURL else { return nil }
          let target = url.resolvingSymlinksInPath()
          let values = try target.resourceValues(forKeys: [.isRegularFileKey])
          guard values.isRegularFile == true,
                FileManager.default.isReadableFile(atPath: target.path) else { return nil }
          targets.append(target)
        }
        return targets
      }.value
      guard let resolved else { return .unsupported }
      files = resolved
    } else {
      guard types.contains(where: { ClipboardSnapshotReader.imageTypes.contains($0.rawValue) }) else {
        return .unsupported
      }
      guard let image = ClipboardHelper.readImageFile(from: pasteboard, into: FileManager.default.temporaryDirectory) else {
        return access(pasteboard) == .allowed ? .unsupported : .permissionDenied
      }
      temporaryImage = image
      files = [image]
    }
    guard pasteboard.changeCount == changeCount else { return .unsupported }

    var links: [String] = []
    var firstError: Error?
    for file in files {
      do {
        links.append(try await uploadFile(file).absoluteString)
      } catch {
        if firstError == nil { firstError = error }
      }
    }
    if let firstError {
      guard !links.isEmpty else { throw firstError }
      return .offerCopy(
        links: links.joined(separator: "\n"),
        partial: true,
        failureReason: firstError.localizedDescription
      )
    }

    // A long upload must not replace something the user has copied in the meantime.
    let text = links.joined(separator: "\n")
    guard pasteboard.changeCount == changeCount else { return .offerCopy(links: text, partial: false) }
    ClipboardHelper.copyText(text, to: pasteboard)
    return .copied
  }
}
