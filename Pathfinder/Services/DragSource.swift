import AppKit

/// 记下正从本应用拖出的是哪些文件，放下时好把 SwiftUI 的副本换回原文件（见 DragCopies）。
///
/// 只对当前这一次拖动有效：任何地方再按下鼠标都意味着新的拖动，之前的记录立即作废。
/// 否则从别的应用拖来一个同名文件时，会错把以前拖过的那个文件移走。
@MainActor
enum DragSource {
    private(set) static var current: [URL] = []
    private static var monitors: [Any] = []

    static func install() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { current = [] }
            return event
        }) { monitors.append(m) }
        // 在别的应用里按下鼠标（监听鼠标事件不需要“辅助功能”权限）
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in
            MainActor.assumeIsolated { current = [] }
        }) { monitors.append(m) }
    }

    static func provider(for url: URL) -> NSItemProvider {
        record([url])
        return NSItemProvider(object: url as NSURL)
    }

    /// 拖动开始时由列表行（每行一次）和网格调用。
    static func record(_ urls: [URL]) {
        current.append(contentsOf: urls.filter { !current.contains($0) })
    }
}
