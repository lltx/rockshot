//
//  WebDAVCloudProvider.swift
//  Rockshot
//
/**
 * [INPUT]: 依赖 Foundation（URLSession）、CloudProvider、CloudConfiguration 与 CloudUploadPathTemplate。
 * [OUTPUT]: 提供 WebDAVCloudProvider 与 WebDAVPreset（实现标准 WebDAV PROPFIND 校验、MKCOL 建目录、PUT 上传、DELETE 删除与公网外链拼接）。
 * [POS]: Services/Cloud 的原生 WebDAV 云存储实现，兼容坚果云、Alist、群晖/威联通 NAS 与 Nextcloud。
 * [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
 */

import Foundation

nonisolated enum WebDAVPreset: String, CaseIterable, Identifiable, Sendable {
  case custom
  case jianguoyun
  case alist
  case synology
  case nextcloud

  var id: String { rawValue }

  var title: String {
    switch self {
    case .custom: return L10n.WebDAV.presetCustom
    case .jianguoyun: return L10n.WebDAV.presetJianguoyun
    case .alist: return "Alist"
    case .synology: return L10n.WebDAV.presetSynology
    case .nextcloud: return "Nextcloud"
    }
  }

  var suggestedEndpoint: String {
    switch self {
    case .custom: return ""
    case .jianguoyun: return "https://dav.jianguoyun.com/dav/"
    case .alist: return "https://your-alist.example.com/dav/"
    case .synology: return "https://nas.example.com:5006/"
    case .nextcloud: return "https://cloud.example.com/remote.php/dav/files/username/"
    }
  }

  var suggestedRemoteDirectory: String {
    switch self {
    case .custom, .jianguoyun, .alist, .synology, .nextcloud:
      return "/rockshot"
    }
  }
}

final class WebDAVCloudProvider: CloudProvider {
  let providerType: CloudProviderType = .webDAV

  private let endpointURL: URL
  private let remoteDirectory: String
  private let uploadPath: CloudUploadPathTemplate?
  private let publicBaseURL: URL?
  private let username: String
  private let password: String
  private let session: URLSessionProtocol

  init(
    config: CloudConfiguration,
    username: String,
    password: String,
    session: URLSessionProtocol = URLSession.shared
  ) {
    let rawEndpoint = (config.endpoint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedEndpoint = rawEndpoint.hasSuffix("/") ? rawEndpoint : rawEndpoint + "/"
    self.endpointURL = URL(string: normalizedEndpoint) ?? URL(string: "https://invalid.webdav.local/")!
    self.remoteDirectory = Self.normalizeDirectory(config.bucket)
    self.uploadPath = config.uploadPath
    if let rawPublic = config.customDomain?.trimmingCharacters(in: .whitespacesAndNewlines),
       !rawPublic.isEmpty {
      let normalized = rawPublic.hasSuffix("/") ? rawPublic : rawPublic + "/"
      self.publicBaseURL = URL(string: normalized)
    } else {
      self.publicBaseURL = nil
    }
    self.username = username
    self.password = password
    self.session = session
  }

  static func normalizeDirectory(_ raw: String) -> String {
    let trimmed = raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return trimmed.isEmpty ? "rockshot" : trimmed
  }

  /// 拼接远程对象键对应的 WebDAV 目标 URL。
  func targetURL(for key: String) -> URL {
    var url = endpointURL
    for segment in key.split(separator: "/").map(String.init) where !segment.isEmpty {
      url.appendPathComponent(segment)
    }
    return url
  }

  func generatePublicURL(for key: String) -> URL {
    guard var base = publicBaseURL else {
      return targetURL(for: key)
    }
    for segment in key.split(separator: "/").map(String.init) where !segment.isEmpty {
      base.appendPathComponent(segment)
    }
    return base
  }

  func validate() async throws {
    guard let scheme = endpointURL.scheme?.lowercased(),
          (scheme == "http" || scheme == "https"),
          let host = endpointURL.host,
          !host.isEmpty,
          host != "invalid.webdav.local"
    else {
      throw CloudError.invalidCredentials
    }

    var request = makeAuthorizedRequest(url: endpointURL, method: "PROPFIND")
    request.setValue("0", forHTTPHeaderField: "Depth")
    request.timeoutInterval = 15

    let (_, response) = try await perform(request)
    guard let http = response as? HTTPURLResponse else {
      throw CloudError.invalidResponse
    }
    switch http.statusCode {
    case 200...299, 207:
      // 尝试确保默认子目录存在（405 表示已存在，视为正常）
      try? await ensureRemoteDirectoryExists()
    case 401, 403:
      throw CloudError.invalidCredentials
    default:
      throw CloudError.uploadFailed(statusCode: http.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
    }
  }

  func upload(
    fileURL: URL,
    contentType: String,
    expireTime _: CloudExpireTime,
    existingKey: String?,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> CloudUploadResult {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw CloudError.fileNotFound(fileURL)
    }
    let key = try existingKey
      ?? uploadPath?.render(fileName: fileURL.lastPathComponent, contentType: contentType)
      ?? makeObjectKey(for: fileURL)
    let data = try Data(contentsOf: fileURL)

    try? await ensureRemoteDirectoryExists(forKey: key)
    progress(0.15)

    let destination = targetURL(for: key)
    var request = makeAuthorizedRequest(url: destination, method: "PUT")
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    request.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
    request.httpBody = data
    request.timeoutInterval = 120

    let (_, response) = try await perform(request)
    guard let http = response as? HTTPURLResponse else {
      throw CloudError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      if http.statusCode == 401 || http.statusCode == 403 {
        throw CloudError.invalidCredentials
      }
      throw CloudError.uploadFailed(
        statusCode: http.statusCode,
        message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
      )
    }

    progress(1.0)
    return CloudUploadResult(
      publicURL: generatePublicURL(for: key),
      key: key,
      fileSize: Int64(data.count),
      uploadedAt: Date()
    )
  }

  func delete(key: String) async throws {
    let destination = targetURL(for: key)
    let request = makeAuthorizedRequest(url: destination, method: "DELETE")
    let (_, response) = try await perform(request)
    guard let http = response as? HTTPURLResponse else {
      throw CloudError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) || http.statusCode == 404 else {
      throw CloudError.uploadFailed(
        statusCode: http.statusCode,
        message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
      )
    }
  }

  func setExpiration(days _: Int) async throws {}

  func removeExpiration() async throws {}

  // MARK: - Helpers

  private func makeObjectKey(for fileURL: URL) -> String {
    let ext = fileURL.pathExtension.isEmpty ? "png" : fileURL.pathExtension.lowercased()
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd_HHmmss"
    let stamp = formatter.string(from: Date())
    let suffix = UUID().uuidString.prefix(6).lowercased()
    return "\(remoteDirectory)/\(stamp)_\(suffix).\(ext)"
  }

  private func ensureRemoteDirectoryExists(forKey key: String? = nil) async throws {
    let pathToCreate: String
    if let key {
      let parts = key.split(separator: "/").dropLast()
      pathToCreate = parts.joined(separator: "/")
    } else {
      pathToCreate = remoteDirectory
    }
    let segments = pathToCreate.split(separator: "/").map(String.init)
    var currentURL = endpointURL
    for segment in segments where !segment.isEmpty {
      currentURL.appendPathComponent(segment, isDirectory: true)
      let request = makeAuthorizedRequest(url: currentURL, method: "MKCOL")
      _ = try? await perform(request)
    }
  }

  private func makeAuthorizedRequest(url: URL, method: String) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = method
    if !username.isEmpty || !password.isEmpty {
      let token = Data("\(username):\(password)".utf8).base64EncodedString()
      request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
    }
    return request
  }

  private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
    do {
      return try await session.data(for: request)
    } catch {
      throw CloudError.networkError(error)
    }
  }
}
