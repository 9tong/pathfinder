import AppKit
import Observation
import Quartz
import SwiftUI

/// 整个窗口的状态：布局、四个面板、当前活动面板与全局显示设置。
@MainActor
@Observable
final class WorkspaceState {
    static let shared = WorkspaceState()

    let panes: [PaneState]
    private(set) var activePaneID = 0

    var layout: PaneLayout {
        didSet {
            UserDefaults.standard.set(layout.rawValue, forKey: "layout")
            if activePaneID >= layout.paneCount { activate(0) }
            // 隐藏的面板仍在视图层级中，确保键盘焦点回到可见的活动面板
            activePane.focusRequest += 1
        }
    }

    var ratios: SplitRatios

    var showHidden: Bool {
        didSet {
            UserDefaults.standard.set(showHidden, forKey: "showHidden")
            panes.forEach { $0.rebuild() }
        }
    }

    var foldersFirst: Bool {
        didSet {
            UserDefaults.standard.set(foldersFirst, forKey: "foldersFirst")
            panes.forEach { $0.rebuild() }
        }
    }

    var sheet: WorkspaceSheet?

    var appearance: AppAppearance = AppAppearance.saved {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: AppAppearance.defaultsKey)
            appearance.apply()
        }
    }

    @ObservationIgnored var paneFrames: [Int: CGRect] = [:]
    @ObservationIgnored weak var mainWindow: NSWindow?

    /// 菜单里的文件命令现在能不能用。“设置”窗口在前、或弹着表单与确认框时不能：
    /// 用户看着别的窗口，⌘D、⇧⌘N 却改动了后面的文件
    private(set) var acceptsFileCommands = true

    private func updateAcceptsFileCommands() {
        let accepts = Self.acceptsFileCommands(key: NSApp.keyWindow, main: mainWindow)
        if accepts != acceptsFileCommands { acceptsFileCommands = accepts }
    }

    /// 应用不在前台时（例如从程序坞的菜单操作）没有 keyWindow，以主窗口为准
    static func acceptsFileCommands(key: NSWindow?, main: NSWindow?) -> Bool {
        key == nil || key === main || key is QLPreviewPanel
    }

    private init() {
        let d = UserDefaults.standard
        layout = d.string(forKey: "layout").flatMap(PaneLayout.init(rawValue:)) ?? .grid
        showHidden = d.bool(forKey: "showHidden")
        foldersFirst = d.object(forKey: "foldersFirst") as? Bool ?? true
        if let data = d.data(forKey: "ratios"), let r = try? JSONDecoder().decode(SplitRatios.self, from: data) {
            ratios = r
        } else {
            ratios = SplitRatios()
        }
        let defaults: [Location] = [
            .folder(KnownPlaces.home), .folder(KnownPlaces.desktop),
            .folder(KnownPlaces.documents), .folder(KnownPlaces.downloads),
        ]
        panes = defaults.enumerated().map { PaneState(id: $0.offset, defaultLocation: $0.element) }
        panes.forEach { $0.workspace = self }
        panes.forEach { $0.start() }
    }

    var activePane: PaneState { panes[activePaneID] }
    var visiblePanes: [PaneState] { Array(panes.prefix(layout.paneCount)) }

    func activate(_ id: Int) {
        guard id != activePaneID, id < layout.paneCount else { return }
        activePaneID = id
        QuickLookController.shared.refreshIfVisible(urls: activePane.selectedURLs)
    }

    func cycleActivePane(backwards: Bool) {
        let count = layout.paneCount
        guard count > 1 else { return }
        activate((activePaneID + (backwards ? count - 1 : 1)) % count)
        activePane.focusRequest += 1
    }

    func paneID(at point: CGPoint) -> Int? {
        for pane in visiblePanes {
            if let frame = paneFrames[pane.id], frame.contains(point) { return pane.id }
        }
        return nil
    }

    func saveRatios() {
        if let data = try? JSONEncoder().encode(ratios) {
            UserDefaults.standard.set(data, forKey: "ratios")
        }
    }

    // MARK: - 动作

    func toggleQuickLook() {
        QuickLookController.shared.toggle(urls: activePane.selectedURLs)
    }

    func showInfo(_ urls: [URL]? = nil) {
        let targets = urls ?? activePane.selectedURLs
        let list = targets.isEmpty ? [activePane.currentFolder].compactMap { $0 } : targets
        guard !list.isEmpty else { return }
        QuickLookController.shared.close()
        sheet = .info(list)
    }

    func open(_ location: Location, inPane id: Int) {
        guard id < panes.count else { return }
        if id >= layout.paneCount {
            layout = id >= 2 ? .grid : .columns
        }
        panes[id].navigate(to: location)
        activate(id)
    }

    func attach(window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.tabbingMode = .disallowed
        QuickLookController.shared.install(in: window)
        hideTitlebarSeparators(in: window)
        // 全屏时工具栏由单独的窗口承载，且会重新应用分栏的分隔线样式，因此进出全屏后需再次处理
        let nc = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { WorkspaceState.shared.updateAcceptsFileCommands() }
            }
        }
        nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated { if let window { FullScreenToolbarFader.shared.start(for: window) } }
        }
        nc.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { FullScreenToolbarFader.shared.stop() }
        }
        if window.styleMask.contains(.fullScreen) { FullScreenToolbarFader.shared.start(for: window) }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.willEnterFullScreenNotification] {
            nc.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    WorkspaceState.shared.hideTitlebarSeparators(in: window)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        WorkspaceState.shared.hideTitlebarSeparators(in: window)
                    }
                }
            }
        }
        DispatchQueue.main.async { [weak window] in
            if let window { WorkspaceState.shared.hideTitlebarSeparators(in: window) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak window] in
            if let window { SidebarCard.checkAvailability(in: window) }
        }
    }

    /// 去掉标题栏下方的分隔线，让工具栏与内容融为一体。
    /// SwiftUI 的 NavigationSplitView 内部是 NSSplitViewController，分隔线样式按分栏单独设置。
    func hideTitlebarSeparators(in window: NSWindow) {
        SidebarCard.apply(in: window)
        window.titlebarSeparatorStyle = .none
        var views: [NSView] = [window.contentView].compactMap { $0 }
        while let view = views.popLast() {
            if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
                controller.splitViewItems.forEach { $0.titlebarSeparatorStyle = .none }
            }
            views.append(contentsOf: view.subviews)
        }
        // 全屏下承载工具栏的窗口；其背景与分隔线由 FullScreenToolbarFader 按滑入程度淡入淡出
        for other in NSApp.windows where other !== window && other.className.contains("ToolbarFullScreen") {
            other.titlebarSeparatorStyle = .none
        }
    }
}
