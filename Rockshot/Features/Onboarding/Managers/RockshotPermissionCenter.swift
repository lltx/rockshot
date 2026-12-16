//
//  RockshotPermissionCenter.swift
//  Rockshot
//
//  [INPUT]: ScreenCaptureManager（屏幕录制）、ClipboardAccess（剪贴板读取）、AXIsProcessTrusted（辅助功能）、
//           SystemNotificationService（通知）；RockshotPermissionDragGuide（拖拽授权浮窗）
//  [OUTPUT]: RockshotPermissionKind、RockshotPermissionStatus、RockshotPermissionCenter
//  [POS]: 引导第 4 步的状态机。界面只渲染它给出的状态，不自己判断权限。
//         每项权限任一时刻只有一个动作；授权落地后自动前进到下一项（参照 Capwise permissions_ui）。
//  [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
//

import AppKit
import ApplicationServices
import AVFoundation
import Combine

// ============================================================
// MARK: - Kind
// ============================================================

enum RockshotPermissionKind: String, CaseIterable, Identifiable {
  case screenRecording
  case clipboard
  case accessibility
  case microphone
  case notifications

  enum Importance { case required, recommended, optional }

  var id: String { rawValue }

  var importance: Importance {
    switch self {
    case .screenRecording, .clipboard: return .required
    case .accessibility: return .recommended
    case .microphone, .notifications: return .optional
    }
  }

  /// 系统设置的这两个列表接受拖入 .app，可以显示拖拽浮窗。
  var supportsDragGuide: Bool { self == .screenRecording || self == .accessibility }

  var symbol: String {
    switch self {
    case .screenRecording: return "rectangle.dashed.badge.record"
    case .clipboard: return "doc.on.clipboard"
    case .accessibility: return "cursorarrow.click.2"
    case .microphone: return "mic.fill"
    case .notifications: return "bell.badge"
    }
  }

  var name: String {
    switch self {
    case .screenRecording: return L10n.RockshotSetup.nameScreen
    case .clipboard: return L10n.RockshotSetup.nameClipboard
    case .accessibility: return L10n.RockshotSetup.nameAccessibility
    case .microphone: return L10n.Onboarding.microphone
    case .notifications: return L10n.RockshotSetup.nameNotifications
    }
  }

  var settingsURL: URL? {
    switch self {
    case .screenRecording:
      return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    case .clipboard:
      return ClipboardAccess.settingsURL
    case .accessibility:
      return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    case .microphone:
      return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    case .notifications:
      return URL(string: "x-apple.systempreferences:com.apple.preference.notifications")
    }
  }
}

// ============================================================
// MARK: - Status
// ============================================================

enum RockshotPermissionStatus: Equatable {
  /// 还没动过；主按钮发起系统请求。
  case pending
  /// 已送去系统设置，等用户打开开关。
  case waiting
  /// 用户在系统设置里关掉了。
  case off
  case skipped
  case granted
}

// ============================================================
// MARK: - Center
// ============================================================

@MainActor
final class RockshotPermissionCenter: ObservableObject {
  /// 当前舞台上的权限；nil 表示全部处理完。
  @Published var focus: RockshotPermissionKind?
  @Published private(set) var granted: Set<RockshotPermissionKind> = []
  @Published private(set) var denied: Set<RockshotPermissionKind> = []
  @Published private(set) var waiting: Set<RockshotPermissionKind> = []
  @Published private(set) var skipped: Set<RockshotPermissionKind> = []
  @Published private(set) var screenNeedsRelaunch = false
  /// 通知在无 bundle 的进程里不可用，此时不展示这一行。
  @Published private(set) var notificationsAvailable = true

  /// 授权后停留在“已开启”画面的时长，再前进到下一项。
  static let advanceDelay: Duration = .milliseconds(1100)

  private let screen = ScreenCaptureManager.shared
  private var pollTimer: Timer?
  private var advanceTask: Task<Void, Never>?
  private var didLoad = false

  var kinds: [RockshotPermissionKind] {
    RockshotPermissionKind.allCases.filter { $0 != .notifications || notificationsAvailable }
  }

  func status(_ kind: RockshotPermissionKind) -> RockshotPermissionStatus {
    if granted.contains(kind) { return .granted }
    if skipped.contains(kind) { return .skipped }
    if waiting.contains(kind) { return .waiting }
    if denied.contains(kind) { return .off }
    return .pending
  }

  var requiredGranted: Bool {
    kinds.filter { $0.importance == .required }.allSatisfy { granted.contains($0) }
  }

  var grantedCount: Int {
    kinds.filter { granted.contains($0) }.count
  }

  // ------------------------------------------------------------
  // MARK: Lifecycle
  // ------------------------------------------------------------

  func start() {
    Task {
      await refresh()
      if !didLoad {
        didLoad = true
        focus = nextOpen(after: nil)
      }
    }
    guard pollTimer == nil else { return }
    let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { _ = Task { await self?.refresh() } }
    }
    RunLoop.main.add(timer, forMode: .common)
    pollTimer = timer
  }

  func stop() {
    pollTimer?.invalidate()
    pollTimer = nil
    advanceTask?.cancel()
    RockshotPermissionDragGuide.shared.stop()
  }

  // ------------------------------------------------------------
  // MARK: Refresh
  // ------------------------------------------------------------

  func refresh() async {
    await screen.checkPermission()
    let notificationAuth = await SystemNotificationService.shared.authorizationStatus()

    var nowGranted: Set<RockshotPermissionKind> = []
    var nowDenied: Set<RockshotPermissionKind> = []
    if screen.hasPermission { nowGranted.insert(.screenRecording) }
    switch ClipboardAccess.current() {
    case .allowed: nowGranted.insert(.clipboard)
    case .denied: nowDenied.insert(.clipboard)
    case .ask, .notDetermined: break
    }
    if AXIsProcessTrusted() { nowGranted.insert(.accessibility) }
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: nowGranted.insert(.microphone)
    case .denied, .restricted: nowDenied.insert(.microphone)
    case .notDetermined: break
    @unknown default: break
    }
    switch notificationAuth {
    case .authorized: nowGranted.insert(.notifications)
    case .denied: nowDenied.insert(.notifications)
    case .notDetermined, .unavailable: break
    }

    if notificationsAvailable != (notificationAuth != .unavailable) {
      notificationsAvailable = notificationAuth != .unavailable
    }
    if screenNeedsRelaunch != screen.requiresRelaunchToActivate {
      screenNeedsRelaunch = screen.requiresRelaunchToActivate
    }
    if denied != nowDenied { denied = nowDenied }

    let newlyGranted = nowGranted.subtracting(granted)
    if granted != nowGranted { granted = nowGranted }
    if !newlyGranted.isEmpty {
      waiting.subtract(newlyGranted)
      skipped.subtract(newlyGranted)
      if let guided = RockshotPermissionDragGuide.shared.kind, newlyGranted.contains(guided) {
        RockshotPermissionDragGuide.shared.stop()
      }
      if let focus, newlyGranted.contains(focus) { scheduleAdvance(from: focus) }
    }
  }

  // ------------------------------------------------------------
  // MARK: Actions
  // ------------------------------------------------------------

  /// 主按钮：未请求过就发起系统请求；请求过、被拒或等待中就打开对应设置页。
  func act(_ kind: RockshotPermissionKind) {
    focus = kind
    Task {
      switch (kind, status(kind)) {
      case (.screenRecording, .pending):
        _ = await screen.requestPermission()
      case (.clipboard, .pending):
        ClipboardAccess.requestOrOpenSettings()
      case (.accessibility, .pending):
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openSettings(for: kind) }
      case (.microphone, .pending):
        _ = await AVCaptureDevice.requestAccess(for: .audio)
      case (.notifications, .pending):
        _ = await SystemNotificationService.shared.requestAuthorization()
      default:
        openSettings(for: kind)
      }
      await refresh()
      guard !granted.contains(kind) else { return }
      // 麦克风与通知的系统弹窗就地给出结果，不必等系统设置。
      if (kind == .notifications || kind == .microphone), status(kind) != .off { return }
      waiting.insert(kind)
      if kind.supportsDragGuide { RockshotPermissionDragGuide.shared.start(for: kind) }
    }
  }

  func skip(_ kind: RockshotPermissionKind) {
    skipped.insert(kind)
    waiting.remove(kind)
    if RockshotPermissionDragGuide.shared.kind == kind { RockshotPermissionDragGuide.shared.stop() }
    focus = nextOpen(after: kind)
  }

  func select(_ kind: RockshotPermissionKind) {
    advanceTask?.cancel()
    focus = kind
  }

  private func openSettings(for kind: RockshotPermissionKind) {
    if kind == .notifications {
      SystemNotificationService.shared.openSystemSettings()
    } else if let url = kind.settingsURL {
      NSWorkspace.shared.open(url)
    }
  }

  // ------------------------------------------------------------
  // MARK: Advance
  // ------------------------------------------------------------

  private func scheduleAdvance(from kind: RockshotPermissionKind) {
    advanceTask?.cancel()
    advanceTask = Task { [weak self] in
      try? await Task.sleep(for: Self.advanceDelay)
      guard let self, !Task.isCancelled, self.focus == kind else { return }
      self.focus = self.nextOpen(after: kind)
    }
  }

  /// 下一项未授权、未跳过的权限，从 `kind` 之后开始找，找不到再从头找。
  private func nextOpen(after kind: RockshotPermissionKind?) -> RockshotPermissionKind? {
    let all = kinds
    let start = kind.flatMap { all.firstIndex(of: $0).map { $0 + 1 } } ?? 0
    let ordered = Array(all[start...]) + Array(all[..<start])
    return ordered.first { status($0) != .granted && status($0) != .skipped }
  }
}
