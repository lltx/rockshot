//
//  L10n+PreferencesShell.swift
//  Rockshot
//
/**
 * [INPUT]: 依赖 L10n.string / L10n.format；键归 Settings.xcstrings（前缀 preferences-general.）
 * [OUTPUT]: 对外提供 L10n.PreferencesShell
 * [POS]: 设置窗口的文案：分区名、截图压缩、折叠块说明、关于页的更新状态、二维码与链接。
 * [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
 */

import Foundation

extension L10n {
  nonisolated enum PreferencesShell {
    static var captureSection: String {
      string(
        "preferences-general.shell.capture-section",
        defaultValue: "Capture",
        comment: "Settings sidebar: capture section"
      )
    }
    static var pngCompressionTitle: String {
      string(
        "preferences-general.shell.png-compression-title",
        defaultValue: "Deep PNG compression",
        comment: "Screenshot setting for additional lossless PNG compression"
      )
    }
    static var pngCompressionDescription: String {
      string(
        "preferences-general.shell.png-compression-description",
        defaultValue: "Compress PNG screenshots without losing image quality or transparency. Large screenshots may take longer to save.",
        comment: "Explains the trade-off when compressing PNG screenshots"
      )
    }
    static var aiSection: String {
      string(
        "preferences-general.shell.ai-section",
        defaultValue: "AI & Translate",
        comment: "Settings sidebar: AI section"
      )
    }
    static var menuBarSummary: String {
      string(
        "preferences-general.shell.summary.menubar",
        defaultValue: "Menu bar icon and menu items",
        comment: "Fold block summary"
      )
    }
    static var permissionsSummary: String {
      string(
        "preferences-general.shell.summary.permissions",
        defaultValue: "Screen recording, accessibility and folder access",
        comment: "Fold block summary"
      )
    }
    static var quickAccessSummary: String {
      string(
        "preferences-general.shell.summary.quick-access",
        defaultValue: "The floating card after each capture",
        comment: "Fold block summary"
      )
    }
    static var annotateSummary: String {
      string(
        "preferences-general.shell.summary.annotate",
        defaultValue: "Editor tools, cropping and drag-out",
        comment: "Fold block summary"
      )
    }
    static var historySummary: String {
      string(
        "preferences-general.shell.summary.history",
        defaultValue: "Floating history panel, retention and storage",
        comment: "Fold block summary"
      )
    }
    static var translateSummary: String {
      string(
        "preferences-general.shell.summary.translate",
        defaultValue: "Target language and translation engine",
        comment: "Fold block summary"
      )
    }
    static var cloudSummary: String {
      string(
        "preferences-general.shell.summary.cloud",
        defaultValue: "Upload to S3, R2 or your own server",
        comment: "Fold block summary"
      )
    }
    static var automationsSummary: String {
      string(
        "preferences-general.shell.summary.automations",
        defaultValue: "Chain several steps to one shortcut",
        comment: "Fold block summary"
      )
    }
    static var commandLineSummary: String {
      string(
        "preferences-general.shell.summary.command-line",
        defaultValue: "The rockshot command for terminals and agents",
        comment: "Fold block summary"
      )
    }
    static var updateAvailable: String {
      string(
        "preferences-general.shell.update-available",
        defaultValue: "Update available",
        comment: "Sidebar dot accessibility label"
      )
    }
    static var expanded: String {
      string(
        "preferences-general.shell.expanded",
        defaultValue: "Expanded",
        comment: "Fold block accessibility value"
      )
    }
    static var collapsed: String {
      string(
        "preferences-general.shell.collapsed",
        defaultValue: "Collapsed",
        comment: "Fold block accessibility value"
      )
    }
    static var aboutTagline: String {
      string(
        "preferences-general.shell.about.tagline",
        defaultValue: "Screenshots and clipboard history in one place",
        comment: "About tagline"
      )
    }
    static var updateChecking: String {
      string(
        "preferences-general.shell.update.checking",
        defaultValue: "Checking for updates…",
        comment: "About update status"
      )
    }
    static var updateUpToDate: String {
      string(
        "preferences-general.shell.update.up-to-date",
        defaultValue: "You're on the latest version",
        comment: "About update status"
      )
    }
    static var updateFailed: String {
      string(
        "preferences-general.shell.update.failed",
        defaultValue: "Couldn't check for updates. Try again later.",
        comment: "About update status"
      )
    }
    static var updateNow: String {
      string(
        "preferences-general.shell.update.now",
        defaultValue: "Update Now",
        comment: "About button"
      )
    }
    static var followTitle: String {
      string(
        "preferences-general.shell.about.follow-title",
        defaultValue: "Follow on WeChat",
        comment: "About QR card title"
      )
    }
    static var followDetail: String {
      string(
        "preferences-general.shell.about.follow-detail",
        defaultValue: "Search 向阳乔木推荐看 in WeChat",
        comment: "About QR card detail"
      )
    }
    static var tipTitle: String {
      string(
        "preferences-general.shell.about.tip-title",
        defaultValue: "Buy Me a Coffee",
        comment: "About QR card title"
      )
    }
    static var tipDetail: String {
      string(
        "preferences-general.shell.about.tip-detail",
        defaultValue: "Scan with WeChat to support future updates",
        comment: "About QR card detail"
      )
    }
    static var linkWebsite: String {
      string(
        "preferences-general.shell.about.link-website",
        defaultValue: "Website",
        comment: "About link"
      )
    }
    static var linkBlog: String {
      string(
        "preferences-general.shell.about.link-blog",
        defaultValue: "Blog",
        comment: "About link"
      )
    }
    static var linkFeedback: String {
      string(
        "preferences-general.shell.about.link-feedback",
        defaultValue: "Feedback",
        comment: "About link"
      )
    }
    static var privacyNote: String {
      string(
        "preferences-general.shell.about.privacy",
        defaultValue: "Captures and clipboard history stay on this Mac. Content leaves it only when you turn on cloud upload or AI.",
        comment: "About privacy line"
      )
    }
    static func updateAvailableVersion(_ version: String) -> String {
      format(
        "preferences-general.shell.update.available-version",
        defaultValue: "Version %@ is available",
        comment: "About update status; %@ is the version",
        version
      )
    }
  }
}
