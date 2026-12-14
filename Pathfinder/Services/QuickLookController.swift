import AppKit
import Quartz

/// 空格键预览。作为响应者插入主窗口的响应链，使 QLPreviewPanel 能找到数据源。
@MainActor
final class QuickLookController: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookController()

    private var urls: [URL] = []

    func install(in window: NSWindow) {
        guard window.nextResponder !== self else { return }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func toggle(urls: [URL]) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    func close() {
        if isVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    func refreshIfVisible(urls: [URL]) {
        guard isVisible, !urls.isEmpty else { return }
        self.urls = urls
        let panel = QLPreviewPanel.shared()!
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
    }

    var itemCount: Int { urls.count }

    // MARK: QLPreviewPanelController

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { urls[index] as NSURL }
    }

    // MARK: QLPreviewPanelDelegate

    /// 单个文件预览时，方向键切换活动面板中的选择，预览随之更新（与 Finder 一致）。
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard event.type == .keyDown, urls.count <= 1 else { return false }
            return InputRouter.shared.handleArrow(event, pane: WorkspaceState.shared.activePane)
        }
    }
}
