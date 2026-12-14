import AppKit

/// 界面外观：跟随系统 / 浅色 / 深色。立即生效，并在下次启动时恢复。
///
/// 应用图标（AppIcon.icon）本身由系统按系统外观渲染浅色/深色/透明/着色版本；
/// 当这里明确选择浅色或深色时，运行中的 Dock 图标也随之切换，保持与界面一致。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    static let defaultsKey = "appearance"

    static var saved: AppAppearance {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    @MainActor
    func apply() {
        switch self {
        case .system:
            NSApp.appearance = nil
            NSApp.applicationIconImage = nil // 交还给系统（含透明、着色等图标样式）
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
            NSApp.applicationIconImage = NSImage(named: "AppIconLight")
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
            NSApp.applicationIconImage = NSImage(named: "AppIconDark")
        }
    }
}
