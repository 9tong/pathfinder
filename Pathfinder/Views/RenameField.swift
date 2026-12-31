import AppKit
import SwiftUI

// MARK: - 就地重命名

/// 直接在文件名位置编辑。回车或点到别处即保存，Esc 取消；默认只选中扩展名之前的部分。
struct InlineRenameField: View {
    let item: FileItem
    let pane: PaneState
    var font: NSFont = .systemFont(ofSize: 12.5)
    var alignment: NSTextAlignment = .natural

    var body: some View {
        RenameTextField(name: item.name, selectedLength: Self.baseNameLength(of: item), font: font, alignment: alignment) { newName in
            pane.finishRename(item, newName: newName?.trimmingCharacters(in: .whitespaces))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5))
    }

    /// 扩展名之前部分的长度（UTF-16）；文件夹与没有扩展名的文件为全名
    static func baseNameLength(of item: FileItem) -> Int {
        let name = item.name as NSString
        return item.isDirectory || name.pathExtension.isEmpty ? name.length : (name.deletingPathExtension as NSString).length
    }
}

/// 单行文本框，名称比文本框长时随光标左右滚动。
/// 不用 SwiftUI 的 TextField：它在列表里不滚动，光标会移到看不见的位置。
struct RenameTextField: NSViewRepresentable {
    let name: String
    let selectedLength: Int
    let font: NSFont
    let alignment: NSTextAlignment
    /// 结束编辑时调用一次；nil 表示取消
    let onFinish: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeNSView(context: Context) -> Field {
        let field = Field(name: name, selectedLength: selectedLength)
        field.delegate = context.coordinator
        field.font = font
        field.alignment = alignment
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        // 不动文字：文件夹刷新时不能覆盖正在输入的内容
        context.coordinator.onFinish = onFinish
        if field.font != font { field.font = font }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        guard let width = proposal.width, width.isFinite else { return CGSize(width: max(size.width, 40), height: size.height) }
        return CGSize(width: width, height: size.height)
    }

    final class Field: NSTextField {
        private let selectedLength: Int
        private var hasStarted = false
        private var lastSelection = NSRange()
        private var selectionObserver: NSObjectProtocol?

        init(name: String, selectedLength: Int) {
            self.selectedLength = selectedLength
            super.init(frame: .zero)
            stringValue = name
            isEditable = true
            isBordered = false
            drawsBackground = false
            focusRingType = .none
            usesSingleLineMode = true
            maximumNumberOfLines = 1
            cell?.wraps = false
            cell?.isScrollable = true
            // 截断（…）会让文本框不再滚动
            cell?.lineBreakMode = .byClipping
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !hasStarted else { return }
            // 等本轮布局结束、宽度确定后再开始编辑
            DispatchQueue.main.async { [weak self] in self?.start() }
        }

        private func start() {
            guard let window, !hasStarted else { return }
            hasStarted = true
            window.makeFirstResponder(self)
            guard let editor = currentEditor() as? NSTextView else { return }
            // 从开头显示，只选中扩展名之前的部分
            lastSelection = NSRange(location: 0, length: selectedLength)
            editor.setSelectedRange(lastSelection)
            editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
            selectionObserver = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: editor, queue: nil) { [weak self] _ in
                // 等系统自己滚动完再检查
                DispatchQueue.main.async { self?.keepCaretVisible() }
            }
        }

        /// 系统的自动滚动不可靠：光标往回越过左边缘时，内容会直接跳回开头，光标仍然看不见。
        /// 这里在每次移动后检查，看不见就滚过去，并在光标外侧留出几个字符。
        private func keepCaretVisible() {
            guard let editor = currentEditor() as? NSTextView, let clip = editor.superview as? NSClipView else { return }
            let selection = editor.selectedRange()
            // 选中一段时，跟随刚移动的那一端
            let caret = selection.location == lastSelection.location ? NSMaxRange(selection) : selection.location
            lastSelection = selection
            let selectsAll = selection.length > 0 && selection.length == (editor.string as NSString).length
            guard !selectsAll, !Self.isDragSelecting(event: NSApp.currentEvent, pressedButtons: NSEvent.pressedMouseButtons), let x = caretX(at: caret, in: editor) else { return }
            var bounds = clip.bounds
            let margin = min(30, bounds.width / 4)
            if x < bounds.minX + 1 {
                bounds.origin.x = max(0, x - margin)
            } else if x > bounds.maxX - 1 {
                bounds.origin.x = min(x + margin, max(editor.frame.width, x + 1)) - bounds.width
            } else {
                return
            }
            clip.scroll(to: bounds.origin)
        }

        /// 正按着鼠标拖选：由系统滚动，不去干预。
        /// 按键状态是全局的（在别的应用里按着也算），所以还要看本应用正在处理的是不是鼠标事件。
        static func isDragSelecting(event: NSEvent?, pressedButtons: Int) -> Bool {
            guard pressedButtons & 1 != 0, let type = event?.type else { return false }
            return type == .leftMouseDown || type == .leftMouseDragged
        }

        private func caretX(at location: Int, in editor: NSTextView) -> CGFloat? {
            guard let layout = editor.textLayoutManager, let content = layout.textContentManager,
                  let position = content.location(content.documentRange.location, offsetBy: location) else { return nil }
            layout.ensureLayout(for: content.documentRange)
            var x: CGFloat?
            layout.enumerateTextSegments(in: NSTextRange(location: position), type: .selection, options: [.upstreamAffinity]) { _, frame, _, _ in
                x = frame.minX
                return false
            }
            return x.map { $0 + editor.textContainerOrigin.x }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onFinish: (String?) -> Void
        private var finished = false

        init(onFinish: @escaping (String?) -> Void) { self.onFinish = onFinish }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): finish(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): finish(nil)
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            finish((notification.object as? NSTextField)?.stringValue)
        }

        private func finish(_ name: String?) {
            guard !finished else { return }
            finished = true
            onFinish(name)
        }
    }
}
