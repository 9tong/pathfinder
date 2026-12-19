import AppKit

/// 界面语言。通过本应用自己的 AppleLanguages 偏好设置生效（重新启动后），
/// 这样菜单栏、文件种类、Finder 文件夹名称、日期等系统提供的文字也会一起切换，保持一致。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    /// 各语言用自身的名称显示，“跟随系统”随当前界面语言显示
    var label: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }

    private static let key = "AppleLanguages"

    /// 只读取本应用自己的设置（不读全局语言列表）
    static var current: AppLanguage {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String],
              let first = languages.first else { return .system }
        if first.hasPrefix("zh") { return .simplifiedChinese }
        if first.hasPrefix("en") { return .english }
        return .system
    }

    /// 当前实际使用的界面语言
    static var effective: AppLanguage {
        (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("zh") ? .simplifiedChinese : .english
    }

    @MainActor
    func apply() {
        guard self != AppLanguage.current else { return }
        switch self {
        case .system: UserDefaults.standard.removeObject(forKey: Self.key)
        default: UserDefaults.standard.set([rawValue], forKey: Self.key)
        }
        UserDefaults.standard.synchronize()
        Self.offerRelaunch()
    }

    @MainActor
    private static func offerRelaunch() {
        let alert = NSAlert()
        alert.messageText = String(localized: "重新启动 Pathfinder 以切换语言")
        alert.informativeText = String(localized: "菜单、文件种类和日期等文字会在重新启动后统一切换。")
        alert.addButton(withTitle: String(localized: "立即重新启动"))
        alert.addButton(withTitle: String(localized: "稍后"))
        // 挂在设置窗口上（它是当前的主窗口），不用全局模态
        FileOps.show(alert, on: NSApp.keyWindow) { response in
            guard response == .alertFirstButtonReturn else { return }
            relaunch()
        }
    }

    @MainActor
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 等当前进程退出后再打开，避免出现两个实例
        task.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}
