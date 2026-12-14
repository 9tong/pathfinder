import AppKit

/// 全屏下的窗口外观调整（每帧检查，仅在全屏时运行）：
/// 1. 工具栏由单独的 NSToolbarFullScreenWindow 承载。它静止在面板上方时保持透明（与窗口模式一致）；
///    随菜单栏滑下、盖住面板时，按遮挡程度逐帧淡入系统自带的背景与分隔线，滑回时再淡出。
/// 2. 系统在全屏下把浮动侧边栏的顶部边距设为 0，这里让它与底部边距保持一致。
@MainActor
final class FullScreenToolbarFader: NSObject {
    static let shared = FullScreenToolbarFader()

    /// 遮挡达到这么多点时背景完全不透明
    private let fadeDistance: CGFloat = 14

    private weak var mainWindow: NSWindow?
    private weak var toolbarWindow: NSWindow?
    private var chromeViews: [NSView] = []
    private var displayLink: CADisplayLink?
    private var currentAlpha: CGFloat = -1
    private weak var sidebarGlass: NSView?

    func start(for window: NSWindow) {
        mainWindow = window
        sidebarGlass = nil
        toolbarWindow = nil
        chromeViews = []
        currentAlpha = -1
        displayLink?.invalidate()
        guard let view = window.contentView else { return }
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        chromeViews.forEach { $0.alphaValue = 1 }
        chromeViews = []
        toolbarWindow = nil
    }

    @objc private func tick() {
        guard let window = mainWindow, window.styleMask.contains(.fullScreen) else { return }
        alignSidebarInsets(in: window)
        guard let toolbar = findToolbarWindow(for: window) else { return }
        if chromeViews.isEmpty || chromeViews.contains(where: { $0.window !== toolbar }) {
            chromeViews = Self.chromeViews(in: toolbar)
            chromeViews.forEach { $0.isHidden = false }
            currentAlpha = -1
        }
        apply(alpha: targetAlpha(main: window, toolbar: toolbar))
    }

    /// 工具栏底边压到面板顶部以下多少，就淡入多少。
    private func targetAlpha(main window: NSWindow, toolbar: NSWindow) -> CGFloat {
        guard toolbar.isVisible else { return 0 }
        let ws = WorkspaceState.shared
        let tops = ws.visiblePanes.compactMap { ws.paneFrames[$0.id]?.minY }
        guard let panesTop = tops.min() else { return 0 }
        // paneFrames 为窗口内容坐标（左上角为原点），换算到屏幕坐标（左下角为原点）
        let panesTopOnScreen = window.frame.maxY - panesTop
        let overlap = panesTopOnScreen - toolbar.frame.minY
        return min(max(overlap / fadeDistance, 0), 1)
    }

    private func apply(alpha: CGFloat) {
        guard abs(alpha - currentAlpha) > 0.01 else { return }
        // 跟随滑动逐帧更新；若是一次性跳变（例如直接出现），用短动画过渡
        let jump = currentAlpha >= 0 && abs(alpha - currentAlpha) > 0.35
        currentAlpha = alpha
        if jump {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                chromeViews.forEach { $0.animator().alphaValue = alpha }
            }
        } else {
            chromeViews.forEach { $0.alphaValue = alpha }
        }
    }

    /// 浮动侧边栏的玻璃面板：让顶部边距等于底部边距。
    /// 面板由 Auto Layout 定位（wrapper.top = glass.top + c，wrapper.bottom = glass.bottom + c），
    /// 全屏时系统把顶部常量设为 0；这里改成与底部相同的边距。
    private func alignSidebarInsets(in window: NSWindow) {
        if sidebarGlass?.window !== window { sidebarGlass = Self.findSidebarGlass(in: window) }
        guard let glass = sidebarGlass, let wrapper = glass.superview else { return }
        let constraints = wrapper.constraints.filter { $0.firstItem === wrapper && $0.secondItem === glass }
        guard let top = constraints.first(where: { $0.firstAttribute == .top && $0.secondAttribute == .top }),
              let bottom = constraints.first(where: { $0.firstAttribute == .bottom && $0.secondAttribute == .bottom }),
              bottom.constant > 0 else { return }
        if abs(top.constant + bottom.constant) > 0.5 {
            top.constant = -bottom.constant
        }
    }

    private static func findSidebarGlass(in window: NSWindow) -> NSView? {
        sidebarWrapper(in: window)?.subviews.first { $0.className.contains("GlassEffectView") }
    }

    /// 第一个分栏（侧边栏）的包装视图
    static func sidebarWrapper(in window: NSWindow) -> NSView? {
        var stack: [NSView] = [window.contentView].compactMap { $0 }
        while let view = stack.popLast() {
            if let split = view as? NSSplitView {
                let wrappers = split.subviews.filter { $0.className.contains("SplitViewItemViewWrapper") }
                return wrappers.min { $0.frame.width < $1.frame.width }
            }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func findToolbarWindow(for window: NSWindow) -> NSWindow? {
        if let toolbarWindow, toolbarWindow.isVisible { return toolbarWindow }
        toolbarWindow = NSApp.windows.first { $0 !== window && $0.className.contains("ToolbarFullScreen") }
        return toolbarWindow
    }

    private static func chromeViews(in window: NSWindow) -> [NSView] {
        var result: [NSView] = []
        var stack: [NSView] = [window.contentView?.superview ?? window.contentView].compactMap { $0 }
        while let view = stack.popLast() {
            let name = view.className
            if name == "NSTitlebarBackgroundView" || name == "NSTitlebarSeparatorView" {
                result.append(view)
            } else {
                stack.append(contentsOf: view.subviews)
            }
        }
        return result
    }
}
