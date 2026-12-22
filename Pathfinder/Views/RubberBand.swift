import SwiftUI

/// 在空白处按住拖动，框选经过的项目（平铺与缩略图视图）。按住 ⌘ 或 ⇧ 时在原有选择上增减。
@MainActor
@Observable
final class RubberBand {
    /// 选框在窗口中的位置（左上角为原点）；nil 表示没有在框选
    private(set) var rect: CGRect?

    @ObservationIgnored private var original: Set<URL> = []
    @ObservationIgnored private var toggles = false
    @ObservationIgnored private var hits: Set<URL> = []

    func begin(pane: PaneState, toggles: Bool) {
        pane.cancelPendingRename()
        self.toggles = toggles
        original = toggles ? pane.selection : []
        hits = []
    }

    func update(to area: CGRect, pane: PaneState) {
        rect = area
        // 只有显示着的格子有位置；已经滚出去的保持滚走前的状态
        for (url, frame) in pane.cellFrames {
            if frame.intersects(area) { hits.insert(url) } else { hits.remove(url) }
        }
        let selection = Self.selection(original: original, hits: hits, toggles: toggles)
        if pane.selection != selection { pane.selection = selection }
    }

    func end(pane: PaneState) {
        guard rect != nil else { return }
        rect = nil
        // 接着用方向键或 ⇧ 点按时，从框选到的第一项算起
        pane.anchor = pane.items.first { hits.contains($0.url) }?.url
        pane.cursor = pane.anchor
    }

    static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    static func selection(original: Set<URL>, hits: Set<URL>, toggles: Bool) -> Set<URL> {
        toggles ? original.symmetricDifference(hits) : hits
    }
}

/// 网格的空白处：点按取消选择，按住拖动框选。铺在滚动内容的最底层。
/// 用 AppKit 视图接收鼠标：SwiftUI 的手势在这里收不到左键，也不能在拖到边缘时自动滚动。
struct BlankArea: NSViewRepresentable {
    let pane: PaneState
    let band: RubberBand

    func makeNSView(context: Context) -> BlankAreaView { BlankAreaView(pane: pane, band: band) }

    func updateNSView(_ view: BlankAreaView, context: Context) {
        view.pane = pane
        view.band = band
    }
}

final class BlankAreaView: NSView {
    var pane: PaneState
    var band: RubberBand
    /// 起点记在内容坐标里：滚动时选框的起点跟着内容走
    private var start: NSPoint?
    private var lastDrag: NSEvent?
    private var scrollTimer: Timer?

    init(pane: PaneState, band: RubberBand) {
        self.pane = pane
        self.band = band
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    #if DEBUG
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { DebugSnapshot.assumeActive }
    #endif

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        lastDrag = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        if lastDrag == nil {
            let p = convert(event.locationInWindow, from: nil)
            guard hypot(p.x - start.x, p.y - start.y) >= 4 else { return }
            band.begin(pane: pane, toggles: !event.modifierFlags.intersection([.command, .shift]).isEmpty)
            // 鼠标停在边缘不动时也要继续滚动
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.track() }
            }
            RunLoop.main.add(timer, forMode: .common)
            scrollTimer = timer
        }
        lastDrag = event
        track()
    }

    override func mouseUp(with event: NSEvent) {
        if lastDrag != nil {
            band.end(pane: pane)
        } else if start != nil, event.modifierFlags.intersection([.command, .shift]).isEmpty {
            pane.clearSelection()
        }
        reset()
        pane.focusRequest += 1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 框选途中视图被移走（例如切换了显示方式）
        if window == nil { band.end(pane: pane); reset() }
    }

    private func reset() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        lastDrag = nil
        start = nil
    }

    private func track() {
        guard let start, let event = lastDrag, let content = window?.contentView else { return }
        autoscroll(with: event)
        let a = convert(start, to: nil), b = event.locationInWindow
        let height = content.bounds.height
        band.update(to: RubberBand.rect(from: CGPoint(x: a.x, y: height - a.y), to: CGPoint(x: b.x, y: height - b.y)), pane: pane)
    }
}
