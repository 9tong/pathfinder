import AppKit
import Testing

/// 就地重命名：名称比文本框长时，光标移到哪里都要看得见。
@MainActor
@Suite struct RenameFieldTests {
    private let name = "a very long file name that will certainly not fit inside the narrow field, final v3.txt"

    private func startEditing(selectedLength: Int) async throws -> (NSWindow, NSTextView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let field = RenameTextField.Field(name: name, selectedLength: selectedLength)
        field.font = .systemFont(ofSize: 12)
        field.frame = NSRect(x: 10, y: 10, width: 120, height: 16)
        window.contentView?.addSubview(field)
        try await Task.sleep(for: .milliseconds(50))
        return (window, try #require(field.currentEditor() as? NSTextView))
    }

    private func isCaretVisible(at location: Int, in editor: NSTextView) -> Bool {
        let text = editor.attributedString().attributedSubstring(from: NSRange(location: 0, length: location))
        let x = text.size().width + (editor.textContainer?.lineFragmentPadding ?? 0)
        return x >= editor.visibleRect.minX - 1 && x <= editor.visibleRect.maxX + 2
    }

    @Test func startsWithBaseNameSelectedAndShowsTheBeginning() async throws {
        let (window, editor) = try await startEditing(selectedLength: name.count - 4)
        defer { window.close() }
        #expect(editor.selectedRange() == NSRange(location: 0, length: name.count - 4))
        #expect(isCaretVisible(at: 0, in: editor))
    }

    @Test func caretStaysVisibleWhereverItMoves() async throws {
        let (window, editor) = try await startEditing(selectedLength: name.count - 4)
        defer { window.close() }
        // 只改选择、不触发系统的自动滚动，单独检验我们自己的保证
        for location in [name.count, 60, 30, 0, 45, name.count - 4, 10] {
            editor.setSelectedRange(NSRange(location: location, length: 0))
            try await Task.sleep(for: .milliseconds(20))
            #expect(isCaretVisible(at: location, in: editor), "光标在第 \(location) 个字符处看不见")
        }
    }

    @Test func extendingTheSelectionFollowsTheMovingEnd() async throws {
        let (window, editor) = try await startEditing(selectedLength: name.count - 4)
        defer { window.close() }
        editor.setSelectedRange(NSRange(location: 40, length: 0))
        editor.setSelectedRange(NSRange(location: 40, length: 40))
        try await Task.sleep(for: .milliseconds(20))
        #expect(isCaretVisible(at: 80, in: editor))
        editor.setSelectedRange(NSRange(location: 5, length: 75))
        try await Task.sleep(for: .milliseconds(20))
        #expect(isCaretVisible(at: 5, in: editor))
    }

    /// 鼠标在别处按着时，用键盘移动光标仍要跟随
    @Test func onlyADragInsideTheAppCountsAsDragSelecting() throws {
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)
        typealias Field = RenameTextField.Field
        #expect(Field.isDragSelecting(event: mouse(.leftMouseDragged), pressedButtons: 1))
        #expect(!Field.isDragSelecting(event: nil, pressedButtons: 1))
        #expect(!Field.isDragSelecting(event: key, pressedButtons: 1))
        #expect(!Field.isDragSelecting(event: mouse(.leftMouseDragged), pressedButtons: 0))
    }
}
