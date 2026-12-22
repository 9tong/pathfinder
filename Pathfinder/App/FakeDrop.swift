#if DEBUG
import AppKit

/// 调试用：模拟从别的应用拖来的内容，交给窗口里登记了拖放的视图处理。
@MainActor
enum FakeDrop {
    static func perform(at point: CGPoint, in window: NSWindow, promise: Bool) {
        let pasteboard = NSPasteboard(name: .init("dev.pathfinder.test.drop"))
        // 文件承诺由另一个进程事先写进这个剪贴板：同一进程里既等文件又写文件会互相等死
        if !promise {
            pasteboard.clearContents()
            let image = NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)!
            let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            pasteboard.writeObjects([item])
        }
        print("FAKEDROP types=\(pasteboard.types?.map(\.rawValue) ?? [])")
        guard let content = window.contentView else { return }
        var stack = [content], targets: [NSView] = []
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        while let view = stack.popLast() {
            if !view.registeredDraggedTypes.isEmpty, view.convert(view.bounds, to: nil).contains(location) { targets.append(view) }
            stack.append(contentsOf: view.subviews)
        }
        let info = Info(window: window, location: location, pasteboard: pasteboard)
        for view in targets {
            let matching = pasteboard.availableType(from: view.registeredDraggedTypes)
            print("FAKEDROP target=\(view.className.prefix(60)) types=\(view.registeredDraggedTypes.count) match=\(matching?.rawValue ?? "none")")
            guard matching != nil else { continue }
            let entered = view.draggingEntered(info)
            print("FAKEDROP entered=\(entered.rawValue)")
            guard entered != [] else { continue }
            _ = view.draggingUpdated(info)
            let prepared = view.prepareForDragOperation(info), performed = prepared && view.performDragOperation(info)
            view.concludeDragOperation(info)
            print("FAKEDROP prepared=\(prepared) performed=\(performed)")
            break
        }
        fflush(stdout)
    }

    @MainActor private final class Info: NSObject, @preconcurrency NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingLocation: NSPoint
        let draggingPasteboard: NSPasteboard
        init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
            draggingDestinationWindow = window
            draggingLocation = location
            draggingPasteboard = pasteboard
        }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 4242 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                    using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            for (i, object) in (draggingPasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []).enumerated() {
                guard let writer = object as? NSPasteboardWriting else { continue }
                var stop: ObjCBool = false
                block(NSDraggingItem(pasteboardWriter: writer), i, &stop)
                if stop.boolValue { return }
            }
        }
    }
}
#endif
