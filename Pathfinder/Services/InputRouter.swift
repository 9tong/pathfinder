import AppKit
import Quartz

/// 全局键盘与鼠标路由：空格预览、方向键、⌘C/⌘V、Tab 切换面板、按字母快速选择等。
/// 正在编辑文本时一律放行，避免与输入框冲突。
@MainActor
final class InputRouter {
    static let shared = InputRouter()
    private var monitors: [Any] = []

    func install() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [unowned self] event in
            self.handleKey(event)
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [unowned self] event in
            self.handleMouse(event)
            return event
        }) { monitors.append(m) }
    }

    // MARK: - 鼠标：点击哪个面板，哪个面板就成为活动面板

    private func handleMouse(_ event: NSEvent) {
        let ws = WorkspaceState.shared
        guard let window = event.window, window === ws.mainWindow, let content = window.contentView else { return }
        let p = event.locationInWindow
        let point = CGPoint(x: p.x, y: content.bounds.height - p.y)
        guard let id = ws.paneID(at: point) else { return }
        let pane = ws.panes[id]
        pane.selectionAtMouseDown = pane.selection
        var isKey = window.isKeyWindow
        #if DEBUG
        if DebugSnapshot.assumeActive { isKey = true }
        #endif
        pane.mouseDownInActivePane = ws.activePaneID == id && isKey && event.type == .leftMouseDown
        ws.activate(id)
        if event.type == .leftMouseDown, pane.viewMode == .list {
            if event.clickCount >= 2 {
                pane.cancelPendingRename()
            } else if let item = listNameHit(event, in: window, pane: pane) {
                pane.handleNameClickInList(item, event: event)
            }
        }
    }

    /// 列表视图：窗口中某点（左上角为原点）所在行的项目，不论哪一列。用于判断拖放落点。
    func listItem(atWindowPoint point: CGPoint, pane: PaneState) -> FileItem? {
        guard let window = WorkspaceState.shared.mainWindow, let content = window.contentView else { return nil }
        let locationInWindow = NSPoint(x: point.x, y: content.bounds.height - point.y)
        guard let hit = content.hitTest(content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow) else { return nil }
        var view: NSView? = hit
        while let v = view, !(v is NSTableView) { view = v.superview }
        guard let table = view as? NSTableView else { return nil }
        let row = table.row(at: table.convert(locationInWindow, from: nil))
        return row >= 0 && row < pane.items.count ? pane.items[row] : nil
    }

    /// 列表视图：判断是否点在某一行的“名称”列上。
    private func listNameHit(_ event: NSEvent, in window: NSWindow, pane: PaneState) -> FileItem? {
        // hitTest 需要父视图坐标系中的点；SwiftUI 的内容视图是翻转坐标，不能直接用它自身的坐标
        guard let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        else { return nil }
        var view: NSView? = hit
        while let v = view, !(v is NSTableView) { view = v.superview }
        // SwiftUI 的 Table 本身是 NSOutlineView 子类；侧边栏不在面板范围内，不会走到这里
        guard let table = view as? NSTableView else { return nil }
        let p = table.convert(event.locationInWindow, from: nil)
        let row = table.row(at: p), column = table.column(at: p)
        guard row >= 0, row < pane.items.count, column >= 0,
              table.tableColumns[column].title == String(localized: "名称") else { return nil }
        return pane.items[row]
    }

    // MARK: - 键盘

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        let ws = WorkspaceState.shared
        guard let window = event.window else { return event }
        if window is QLPreviewPanel { return event }
        guard window === ws.mainWindow, ws.sheet == nil, NSApp.modalWindow == nil, window.attachedSheet == nil else { return event }
        if isEditingText(in: window) {
            if event.keyCode == 53, ws.activePane.isSearchVisible,
               ws.activePane.renamingURL == nil, !ws.activePane.isEditingPath { // Esc 关闭搜索
                ws.activePane.closeSearch()
                window.makeFirstResponder(nil)
                return nil
            }
            return event
        }

        let pane = ws.activePane
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command), shift = flags.contains(.shift)
        let opt = flags.contains(.option), ctrl = flags.contains(.control)

        switch event.keyCode {
        case 49 where !cmd && !ctrl: // 空格
            ws.toggleQuickLook()
            return nil
        case 36, 76: // 回车
            if cmd { pane.openSelection() } else { pane.beginRenameSelection() }
            return nil
        case 125 where cmd: // ⌘↓
            pane.openSelection()
            return nil
        case 126 where cmd: // ⌘↑
            pane.goUp()
            return nil
        case 123, 124, 125, 126:
            if tableHasFocus(in: window, pane: pane) { return event }
            return handleArrow(event, pane: pane) ? nil : event
        case 51 where cmd && shift: // ⇧⌘⌫ 交给菜单“清倒废纸篓…”
            return event
        case 51 where cmd && opt: // ⌥⌘⌫ 立即删除
            pane.deleteSelectionImmediately()
            return nil
        case 51 where cmd: // ⌘⌫
            pane.trashSelection()
            return nil
        case 48 where !cmd && !ctrl: // Tab
            ws.cycleActivePane(backwards: shift)
            return nil
        case 53: // Esc
            if !pane.selection.isEmpty { pane.selection = [] }
            return nil
        default:
            break
        }

        if cmd, !ctrl, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "c" where !shift && !opt:
                pane.copySelectionToPasteboard()
                return nil
            case "x" where !shift && !opt:
                pane.cutSelectionToPasteboard()
                return nil
            case "v" where !shift:
                pane.paste(move: opt)
                return nil
            case "a" where !shift && !opt:
                pane.selectAll()
                return nil
            default:
                return event
            }
        }

        if !cmd, !ctrl, !opt, let chars = event.characters, chars.count == 1,
           let scalar = chars.unicodeScalars.first,
           CharacterSet.alphanumerics.union(.punctuationCharacters).contains(scalar) {
            pane.typeSelect(chars)
            return nil
        }
        return event
    }

    @discardableResult
    func handleArrow(_ event: NSEvent, pane: PaneState) -> Bool {
        let extend = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 123: pane.moveSelection(dx: -1, dy: 0, extend: extend)
        case 124: pane.moveSelection(dx: 1, dy: 0, extend: extend)
        case 125: pane.moveSelection(dx: 0, dy: 1, extend: extend)
        case 126: pane.moveSelection(dx: 0, dy: -1, extend: extend)
        default: return false
        }
        return true
    }

    private func isEditingText(in window: NSWindow) -> Bool {
        if let text = window.firstResponder as? NSTextView { return text.isEditable }
        return false
    }

    /// 列表模式下若活动面板的表格持有焦点，方向键交给原生表格处理。
    private func tableHasFocus(in window: NSWindow, pane: PaneState) -> Bool {
        guard pane.viewMode == .list,
              let table = window.firstResponder as? NSTableView,
              let content = window.contentView,
              let frame = WorkspaceState.shared.paneFrames[pane.id] else { return false }
        let r = table.convert(table.visibleRect, to: nil)
        return frame.contains(CGPoint(x: r.midX, y: content.bounds.height - r.midY))
    }
}
