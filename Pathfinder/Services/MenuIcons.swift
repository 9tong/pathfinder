import AppKit

/// macOS 27 起，AppKit 默认隐藏菜单项的图标，要逐项声明才会显示；SwiftUI 没有对应的写法，
/// 这里在菜单弹出时统一设置（子菜单一并处理）。主菜单栏保持系统样式。macOS 26 默认就显示。
@MainActor
enum MenuIcons {
    private static var observer: NSObjectProtocol?

    static func install() {
        guard #available(macOS 27, *), observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                guard let menu, !isInMainMenu(menu) else { return }
                showImages(in: menu)
            }
        }
    }

    private static func isInMainMenu(_ menu: NSMenu) -> Bool {
        var top = menu
        while let parent = top.supermenu { top = parent }
        return top === NSApp.mainMenu
    }

    @available(macOS 27, *)
    private static func showImages(in menu: NSMenu) {
        menu.update()
        for item in menu.items {
            if item.image != nil, item.preferredImageVisibility != .visible {
                item.preferredImageVisibility = .visible
            }
            if let submenu = item.submenu { showImages(in: submenu) }
        }
    }
}
