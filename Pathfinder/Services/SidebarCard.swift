import AppKit
import SwiftUI

/// macOS 27 起，系统不再把 NavigationSplitView 的侧边栏做成悬浮卡片：玻璃面板贴满分栏、没有圆角，
/// 而且默认样式看不出玻璃的边缘与折射。这里还原悬浮的液态玻璃卡片，自下而上分三层：
/// 1. 透出桌面的模糊底（玻璃只有在背后有内容时才看得出来）；
/// 2. 淡淡的配色渐变与光泽；
/// 3. 系统的玻璃面板（改用 clear 样式，保留边缘折射，并用配色给玻璃本身染色），颗粒、边缘高光与列表内容在玻璃之上。
/// 卡片外侧再加一圈柔和的投影，让它浮起来。
/// 上、下、左留边并加圆角；卡片向右多占 inset，面板网格相应让开（见 MainView）。
/// macOS 26 上系统自己会画卡片，无需处理。
///
/// 这依赖系统内部的视图结构。结构变了、找不到玻璃面板时就什么都不改，用系统自带的样子（见 Status）。
@MainActor
enum SidebarCard {
    /// 卡片是否真的画出来了；画不出来时，界面其余部分不要为它让位
    @Observable
    final class Status {
        fileprivate(set) var isAvailable = true
    }
    static let status = Status()

    static let inset: CGFloat = 8
    static let cornerRadius: CGFloat = 18
    /// 是否由这里绘制卡片
    static var isActive: Bool {
        if #available(macOS 27, *) { status.isAvailable } else { false }
    }
    /// 已应用到玻璃上的主题，主题变化时才重新染色
    private static var tintedTheme: SidebarTheme?
    static let backdropID = NSUserInterfaceItemIdentifier("pathfinder.sidebar.backdrop")
    private static let themeID = NSUserInterfaceItemIdentifier("pathfinder.sidebar.theme")

    /// 收起或展开侧边栏。直接找到分栏控制器：走响应链的话，窗口没有焦点时找不到它，点击会没反应。
    static func toggleSidebar() {
        if let window = WorkspaceState.shared.mainWindow { splitController(in: window)?.toggleSidebar(nil) }
    }

    private static func splitController(in window: NSWindow) -> NSSplitViewController? {
        var views: [NSView] = [window.contentView].compactMap { $0 }
        while let view = views.popLast() {
            if let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController { return controller }
            views.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 侧边栏那一栏的外框：侧边栏控制器的视图往上，直到 NSSplitView 的直接子视图。只用公开接口。
    static func sidebarWrapper(in window: NSWindow) -> NSView? {
        guard let controller = splitController(in: window),
              let item = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) ?? controller.splitViewItems.first,
              item.viewController.isViewLoaded else { return nil }
        var view = item.viewController.view
        while let parent = view.superview, parent !== controller.splitView { view = parent }
        return view.superview === controller.splitView ? view : nil
    }

    /// 窗口布局完成后调用：找不到玻璃面板就改用系统样式。
    static func checkAvailability(in window: NSWindow) {
        guard #available(macOS 27, *) else { return }
        let found = sidebarWrapper(in: window).map { glass(in: $0) != nil } ?? false
        if status.isAvailable != found { status.isAvailable = found }
    }

    @available(macOS 26, *)
    private static func glass(in wrapper: NSView) -> NSGlassEffectView? {
        wrapper.subviews.lazy.compactMap { $0 as? NSGlassEffectView }.first
    }

    static func apply(in window: NSWindow) {
        guard #available(macOS 27, *),
              let wrapper = sidebarWrapper(in: window), let glass = glass(in: wrapper) else { return }
        if glass.cornerRadius != cornerRadius { glass.cornerRadius = cornerRadius }
        if glass.style != .clear { glass.style = .clear }
        let theme = SidebarStore.shared.theme
        if tintedTheme != theme {
            tintedTheme = theme
            glass.tintColor = theme.glassTint
        }
        for constraint in wrapper.constraints where constraint.firstAttribute == constraint.secondAttribute {
            let offset: CGFloat
            switch constraint.firstAttribute {
            // 左右都向右平移（玻璃比分栏外框右侧多出 inset）：玻璃必须与外框等宽，
            // 否则 SwiftUI 记住的是玻璃宽度，每次收起再展开、每次重启，侧边栏都会窄一截
            case .leading, .left, .trailing, .right, .top: offset = inset
            case .bottom: offset = -inset
            default: continue
            }
            // 约束可能写成 glass = wrapper + c，也可能写成 wrapper = glass + c
            let constant: CGFloat
            if constraint.firstItem === glass, constraint.secondItem === wrapper {
                constant = offset
            } else if constraint.firstItem === wrapper, constraint.secondItem === glass {
                constant = -offset
            } else {
                continue
            }
            if constraint.constant != constant { constraint.constant = constant }
        }
        // 分隔线贯穿整个窗口高度，会从卡片的圆角处露出来；只隐去外观，保留拖动调整宽度
        for view in wrapper.superview?.subviews ?? [] where view.className.contains("SplitDividerView") {
            if view.alphaValue != 0 { view.alphaValue = 0 }
        }
        installLayers(behind: glass, in: wrapper)
    }

    /// 在玻璃下方放入模糊底与配色层，并让它们始终与玻璃同样大小
    private static func installLayers(behind glass: NSGlassEffectView, in wrapper: NSView) {
        guard !wrapper.subviews.contains(where: { $0.identifier == backdropID }) else { return }

        let backdrop = NSVisualEffectView()
        backdrop.identifier = backdropID
        backdrop.material = .sidebar
        backdrop.blendingMode = .behindWindow
        backdrop.maskImage = roundedMask()

        let theme = NSHostingView(rootView: SidebarThemeLayer(layers: .gradient, cornerRadius: cornerRadius).environment(SidebarStore.shared))
        theme.identifier = themeID
        theme.safeAreaRegions = []

        let shadow = CardShadowView(cornerRadius: cornerRadius)

        for layer in [shadow, backdrop, theme] as [NSView] {
            layer.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(layer, positioned: .below, relativeTo: glass)
            NSLayoutConstraint.activate([
                layer.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                layer.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                layer.topAnchor.constraint(equalTo: glass.topAnchor),
                layer.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            ])
        }
    }

    /// 可拉伸的圆角遮罩（behindWindow 的模糊底要用 maskImage 才能裁出圆角）
    private static func roundedMask() -> NSImage {
        let side = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}

/// 卡片外侧的投影。卡片是半透明的，所以用遮罩挖掉卡片内部，投影只留在外面。
private final class CardShadowView: NSView {
    private let cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard let layer else { return }
        let card = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        layer.shadowPath = card
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.16
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: -3)
        let mask = CAShapeLayer()
        let outside = CGMutablePath()
        outside.addRect(bounds.insetBy(dx: -48, dy: -48))
        outside.addPath(card)
        mask.path = outside
        mask.fillRule = .evenOdd
        layer.mask = mask
    }
}

/// 单独的视图读取主题，拖动滑块时只重绘配色层，不重建侧边栏列表。
struct SidebarThemeLayer: View {
    var layers: SidebarThemeBackground.Layers = .all
    var cornerRadius: CGFloat = 0
    @Environment(SidebarStore.self) private var store
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }
    private var highlight: Double { scheme == .dark ? 0.55 : 1 }

    var body: some View {
        ZStack {
            SidebarThemeBackground(theme: store.theme, layers: layers)
            if layers == .gradient {
                // 玻璃的光泽：左上方受光，向下渐隐
                LinearGradient(stops: [.init(color: .white.opacity(0.28 * highlight), location: 0),
                                       .init(color: .white.opacity(0.06 * highlight), location: 0.35),
                                       .init(color: .white.opacity(0), location: 0.6)],
                               startPoint: .topLeading, endPoint: .bottom)
            }
            if layers == .grain {
                // 边缘高光：左上最亮，右下有一点反光
                shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.85 * highlight), location: 0),
                                                          .init(color: .white.opacity(0.18 * highlight), location: 0.45),
                                                          .init(color: .white.opacity(0.4 * highlight), location: 1)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}
