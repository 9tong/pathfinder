#if DEBUG
import AppKit
import SwiftUI

/// 仅调试构建：设置环境变量 PATHFINDER_SNAPSHOT=/path/prefix 后，
/// 应用会定时把自己的主窗口截图为 prefix-N.png，便于在无屏幕录制权限时检查界面。
@MainActor
enum DebugSnapshot {
    private static var debugWindows: [NSWindow] = []
    /// 自动化测试时应用常被系统切到后台；设置 PATHFINDER_ASSUME_ACTIVE=1 时视为前台活动应用
    static let assumeActive = ProcessInfo.processInfo.environment["PATHFINDER_ASSUME_ACTIVE"] != nil

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    static func startIfRequested() {
        guard let prefix = ProcessInfo.processInfo.environment["PATHFINDER_SNAPSHOT"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let script = ProcessInfo.processInfo.environment["PATHFINDER_SCRIPT"]?.split(separator: ";").map(String.init) ?? []
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            capture("\(prefix)-0.png")
            for (i, step) in script.enumerated() {
                run(step)
                try? await Task.sleep(for: .seconds(1.6))
                capture("\(prefix)-\(i + 1).png")
            }
        }
    }

    private static func run(_ step: String) {
        let ws = WorkspaceState.shared
        let parts = step.split(separator: "=", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "layout": if let l = PaneLayout(rawValue: arg) { ws.layout = l }
        case "mode": if let m = ViewMode(rawValue: arg) { ws.activePane.viewMode = m }
        case "activate": if let i = Int(arg) { ws.activate(i) }
        case "go": ws.activePane.navigate(to: arg == "recents" ? .recents : .folder(URL(fileURLWithPath: arg)))
        case "search": ws.activePane.requestSearchFocus(); ws.activePane.searchText = arg
        case "select": ws.activePane.moveSelection(dx: 0, dy: 0, extend: false); ws.activePane.moveSelection(dx: Int(arg) ?? 1, dy: 0, extend: false)
        case "sort": if let f = SortField(rawValue: arg) { ws.activePane.setSort(f) }
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "ql": ws.toggleQuickLook()
        case "info": ws.showInfo()
        case "goto": ws.sheet = .goToFolder(paneID: ws.activePaneID)
        case "dismiss": ws.sheet = nil
        case "fullscreen": ws.mainWindow?.toggleFullScreen(nil)
        case "dump": dump()
        case "sidebar": dumpSidebar()
        case "dragdivider": // 从分隔线处真实拖动（经事件队列）dragdivider=dx，再打印侧边栏宽度
            guard let window = ws.mainWindow, let wrapper = SidebarCard.sidebarWrapper(in: window) else { break }
            let dx = CGFloat(Double(arg) ?? 40)
            let start = NSPoint(x: wrapper.frame.maxX - 0.25, y: window.contentView!.bounds.midY)
            print("DIVIDER before width=\(wrapper.frame.width)")
            func post(_ type: NSEvent.EventType, _ x: CGFloat) {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            post(.leftMouseDown, start.x)
            for i in 1...6 { post(.leftMouseDragged, start.x + dx * CGFloat(i) / 6) }
            post(.leftMouseUp, start.x + dx)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { print("DIVIDER after width=\(wrapper.frame.width)"); fflush(stdout) }
        case "fakedesktop": // 截图拿不到桌面：在玻璃下方放一张彩色底，模拟透出来的壁纸
            if let window = ws.mainWindow, let wrapper = SidebarCard.sidebarWrapper(in: window),
               let backdrop = wrapper.subviews.first(where: { $0.identifier == SidebarCard.backdropID }) {
                let fake = NSHostingView(rootView: ZStack {
                    LinearGradient(colors: [.orange, .pink, .purple, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color(nsColor: .windowBackgroundColor).opacity(0.5)
                })
                fake.safeAreaRegions = [] // 否则渐变会让开工具栏，顶部多出一条硬边
                fake.frame = backdrop.frame
                fake.autoresizingMask = [.width, .height]
                wrapper.addSubview(fake, positioned: .above, relativeTo: backdrop)
            }
        case "notint":
            if let window = ws.mainWindow, let wrapper = SidebarCard.sidebarWrapper(in: window) {
                wrapper.subviews.lazy.compactMap { $0 as? NSGlassEffectView }.first?.tintColor = nil
            }
        case "glassstyle": // glassstyle=clear|regular
            if let window = ws.mainWindow, let wrapper = SidebarCard.sidebarWrapper(in: window),
               let glass = wrapper.subviews.lazy.compactMap({ $0 as? NSGlassEffectView }).first {
                glass.style = arg == "clear" ? .clear : .regular
            }
        case "toolbarviews": // 打印工具栏中侧边栏按钮一带的视图层级（窗口坐标）
            for window in NSApp.windows {
                guard let frameView = window.contentView?.superview else { continue }
                func walk(_ v: NSView, _ d: Int) {
                    let r = v.convert(v.bounds, to: nil)
                    if r.minX < 300, r.maxY > window.frame.height - 70, r.width < 300, d > 1 {
                        print("TB \(String(repeating: " ", count: min(d, 14)))\(v.className.prefix(52)) \(r) alpha=\(v.alphaValue) hidden=\(v.isHidden)")
                    }
                    v.subviews.forEach { walk($0, d + 1) }
                }
                print("TBWIN \(window.className) \(window.frame) items=\(window.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [])")
                walk(frameView, 0)
            }
        case "togglesidebar": SidebarCard.toggleSidebar()
        case "anim": // 带动画切换布局并测量帧间隔
            if let l = PaneLayout(rawValue: arg) {
                FrameMeter.shared.start(label: "→\(arg)")
                withAnimation(.smooth(duration: 0.38)) { ws.layout = l }
            }
        case "costRatio": // 模拟“逐帧改变面板尺寸”的布局开销
            var times: [Double] = []
            for i in 0..<20 {
                let t0 = CACurrentMediaTime()
                ws.ratios.horizontal = 0.3 + 0.02 * CGFloat(i)
                forceLayout()
                times.append((CACurrentMediaTime() - t0) * 1000)
            }
            print(String(format: "COST per-frame relayout: avg %.1fms max %.1fms", times.reduce(0, +) / Double(times.count), times.max() ?? 0))
            ws.ratios.horizontal = 0.5
        case "costResize": // 模拟侧边栏动画：程序化地逐帧改变窗口宽度（非用户拖动）
            guard let window = ws.mainWindow else { break }
            let original = window.frame
            var times: [Double] = []
            for i in 1...20 {
                var f = original
                f.size.width -= CGFloat(i) * 11
                let t0 = CACurrentMediaTime()
                window.setFrame(f, display: false)
                forceLayout()
                times.append((CACurrentMediaTime() - t0) * 1000)
            }
            print(String(format: "COST resize frame: avg %.1fms max %.1fms", times.reduce(0, +) / Double(times.count), times.max() ?? 0))
            window.setFrame(original, display: true)
        case "costLoop": // 反复切换布局，便于采样分析
            let t0 = CACurrentMediaTime()
            for i in 0..<40 {
                ws.layout = i % 2 == 0 ? .single : .grid
                forceLayout()
            }
            print(String(format: "COST loop avg %.1fms", (CACurrentMediaTime() - t0) * 1000 / 40))
        case "costLayout": // 一次性切换布局（不带动画）的开销
            if let l = PaneLayout(rawValue: arg) {
                let t0 = CACurrentMediaTime()
                ws.layout = l
                forceLayout()
                print(String(format: "COST jump to %@: %.1fms", arg, (CACurrentMediaTime() - t0) * 1000))
            }
        case "settingsWindow": // 直接用 NSWindow 承载设置视图，便于截图检查
            let host = NSHostingController(rootView: SettingsView().environment(ws))
            let window = NSWindow(contentViewController: host)
            window.title = "Settings"
            window.orderFrontRegardless()
            debugWindows.append(window)
        case "settings":
            let ok = NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                print("SETTINGS sent=\(ok) windows=\(NSApp.windows.map { "\($0.title)|\($0.isVisible)|\(Int($0.frame.width))" })")
            }
        case "appearance":
            if let a = AppAppearance(rawValue: arg) {
                ws.appearance = a
                // 取图标底板区域（左下角内侧）的亮度判断是浅色还是深色版本
                var tag = "none"
                if let icon = NSApp.applicationIconImage,
                   let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    icon.draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
                    NSGraphicsContext.restoreGraphicsState()
                    let b = rep.colorAt(x: 14, y: 50)?.brightnessComponent ?? -1
                    tag = String(format: "plateBrightness=%.2f", b)
                }
                print("APPEARANCE \(arg) app=\(NSApp.effectiveAppearance.name.rawValue) dockIcon=\(tag)")
            }
        case "newfolder": ws.activePane.newFolder()
        case "theme": // theme=明暗:预设序号[:浓度:颗粒:粗细]，如 theme=auto:0:0.6:0.4:2；theme=off 关闭
            let store = SidebarStore.shared
            let f = arg.split(separator: ":").map(String.init)
            if arg == "off" { store.theme.isEnabled = false; break }
            if let tone = SidebarTheme.Tone(rawValue: f[0]) { store.theme.tone = tone }
            if f.count > 1, let i = Int(f[1]), SidebarTheme.Preset.all.indices.contains(i) { store.theme.tints = SidebarTheme.Preset.all[i].tints }
            if f.count > 2, let v = Double(f[2]) { store.theme.intensity = v }
            if f.count > 3, let v = Double(f[3]) { store.theme.grain = v }
            if f.count > 4, let v = Int(f[4]) { store.theme.grainSize = v }
            store.theme.isEnabled = true
        case "transparency": if let v = Double(arg) { SidebarStore.shared.theme.transparency = v }
        case "themeEditor": SidebarStore.shared.isThemeEditorPresented = arg != "off"
        case "trashsel": ws.activePane.trashSelection()
        case "deletesel": DispatchQueue.main.async { ws.activePane.deleteSelectionImmediately() } // 不经按键，直接走“立即删除…”
        case "paneselectall": ws.activePane.selectAll()
        case "cmdbackspace": // 真实的 ⌘⌫ 按键事件，经由 InputRouter；cmdbackspace=opt / shift 加上 ⌥ / ⇧
            if let window = ws.mainWindow {
                var mods: NSEvent.ModifierFlags = [.command]
                if arg.contains("opt") { mods.insert(.option) }
                if arg.contains("shift") { mods.insert(.shift) }
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                                                charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        case "modalbutton": // modalbutton=标题：打印当前模态窗口或主窗口表单里的文字与按钮，并按下指定按钮（只打印时传空）
            if let w = NSApp.modalWindow ?? ws.mainWindow?.attachedSheet, let root = w.contentView {
                func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
                let views = all(root)
                let texts = views.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
                let buttons = views.compactMap { $0 as? NSButton }
                print("MODAL texts=\(texts) buttons=\(buttons.map { "\($0.title)[\($0.keyEquivalent == "\r" ? "return" : $0.keyEquivalent)]" })")
                buttons.first { $0.title == arg }?.performClick(nil)
            } else {
                print("MODAL none")
            }
        case "dup": FileOps.duplicate(ws.activePane.selectedURLs) { ws.activePane.reload() }
        case "renameto":
            if let item = ws.activePane.selectedItems.first { ws.activePane.rename(item, to: arg) }
        case "ls":
            let names = (try? FileManager.default.contentsOfDirectory(atPath: ws.activePane.currentFolder?.path ?? "")) ?? []
            print("LS \(names.sorted()) selected=\(ws.activePane.selectedItems.map(\.name))")
        case "cmdz", "shiftcmdz": // 经由主菜单的按键等价处理 ⌘Z / ⇧⌘Z，与真实按键路径一致
            let flags: NSEvent.ModifierFlags = parts[0] == "cmdz" ? [.command] : [.command, .shift]
            let chars = parts[0] == "cmdz" ? "z" : "Z"
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                            windowNumber: ws.mainWindow?.windowNumber ?? 0, context: nil,
                                            characters: chars, charactersIgnoringModifiers: chars,
                                            isARepeat: false, keyCode: 6) {
                let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
                print("KEY \(parts[0]) handled=\(handled) responder=\(type(of: ws.mainWindow?.firstResponder as Any))")
            }
        case "chainundo", "chainredo": // 不依赖键盘窗口：沿主窗口响应链找到处理 undo:/redo: 的对象并执行
            let sel = Selector(parts[0] == "chainundo" ? "undo:" : "redo:")
            var r: NSResponder? = ws.mainWindow?.firstResponder
            while let cur = r, !cur.responds(to: sel) { r = cur.nextResponder }
            print("CHAIN \(parts[0]) handler=\(String(describing: r.map { type(of: $0) }))")
            r?.tryToPerform(sel, with: nil)
        case "editmenu": // 打印“编辑”菜单中撤销 / 重做项的标题与可用状态
            let um = ws.mainWindow?.undoManager
            print("UM \(String(describing: um)) canUndo=\(um?.canUndo ?? false) title=\(um?.undoMenuItemTitle ?? "-") key=\(NSApp.keyWindow === ws.mainWindow) fr=\(String(describing: ws.mainWindow?.firstResponder)) delegate=\(String(describing: ws.mainWindow?.delegate))")
            for item in NSApp.mainMenu?.items ?? [] {
                guard let menu = item.submenu, menu.items.contains(where: { $0.action == Selector(("undo:")) }) else { continue }
                menu.update()
                for i in menu.items where [Selector(("undo:")), Selector(("redo:"))].contains(i.action) {
                    print("MENU \(i.title) enabled=\(i.isEnabled) key=\(i.keyEquivalent) target=\(String(describing: i.target))")
                }
            }
        case "selectname":
            if let item = ws.activePane.items.first(where: { $0.name == arg }) { ws.activePane.selectAndReveal(item.url) }
        case "rename": ws.activePane.beginRenameSelection()
        case "editkey": // editkey=right*40：向正在编辑的文本框连按方向键等（left、right、home、end，可加 shift+ 或 cmd+）
            let bits = arg.split(separator: "*").map(String.init)
            let shift = bits[0].hasPrefix("shift+"), cmd = bits[0].hasPrefix("cmd+")
            let codes: [String: (UInt16, Int)] = ["left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey),
                                                  "home": (115, NSHomeFunctionKey), "end": (119, NSEndFunctionKey)]
            if let (code, char) = codes[bits[0].split(separator: "+").last.map(String.init) ?? ""] {
                let count = bits.count > 1 ? Int(bits[1]) ?? 1 : 1
                Task { @MainActor in
                    // 按键盘连发的节奏逐个按，每次都检查光标是否看得见
                    var hidden: [Int] = []
                    for _ in 0..<count {
                        key(code, String(UnicodeScalar(UInt32(char))!), flags: shift ? [.function, .numericPad, .shift] : cmd ? [.function, .numericPad, .command] : [.function, .numericPad])
                        try? await Task.sleep(for: .milliseconds(30))
                        if let caret = caretState(), !caret.shown { hidden.append(caret.location) }
                    }
                    print("EDITKEY \(arg) hidden=\(hidden.count) at=\(hidden)")
                }
            }
        case "editclick": // editclick=x,y：直接交给该点的视图处理一次点击（测试窗口不在前台时，系统会吞掉第一次点击）
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2, let window = ws.mainWindow, let content = window.contentView {
                let location = NSPoint(x: xy[0], y: content.bounds.height - xy[1])
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
                print("EDITCLICK hit=\(hit?.className ?? "-")")
                if let up = event(.leftMouseUp), let down = event(.leftMouseDown) {
                    NSApp.postEvent(up, atStart: false)
                    hit?.mouseDown(with: down)
                }
            }
        case "caret": printCaret() // 打印正在编辑的文本框里光标的位置，以及它是否看得见
        case "float": // 测量时把窗口浮在最上层，避免被遮挡时系统节流渲染
            ws.mainWindow?.level = .floating
            ws.mainWindow?.orderFrontRegardless()
        case "activateApp": NSApp.activate(ignoringOtherApps: true); ws.mainWindow?.makeKeyAndOrderFront(nil)
        case "dragfrom": // dragfrom=x,y：从该点开始拖动（经事件队列），稍后打印拖动剪贴板里的文件路径，再松开
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            guard xy.count == 2 else { break }
            let p = CGPoint(x: xy[0], y: xy[1])
            let before = NSPasteboard(name: .drag).changeCount
            click(at: p, types: [.leftMouseDown])
            for i in 1...8 { click(at: CGPoint(x: p.x + CGFloat(i) * 6, y: p.y + CGFloat(i) * 4), types: [.leftMouseDragged]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let pb = NSPasteboard(name: .drag)
                print("DRAGPB changed=\(pb.changeCount != before) items=\(pb.pasteboardItems?.count ?? 0)")
                for item in pb.pasteboardItems ?? [] {
                    let data = item.data(forType: .fileURL)
                    print("DRAGPB types=\(item.types.map(\.rawValue)) url=\(item.string(forType: .fileURL) ?? "nil") data=\(data.flatMap { String(data: $0, encoding: .utf8) } ?? "nil")")
                }
                let objs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                print("DRAGPB readObjects=\(objs.map(\.path))")
                fflush(stdout)
                // 留 8 秒，便于从另一个进程读取拖动剪贴板（和真实的接收方一样）
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { click(at: CGPoint(x: p.x + 48, y: p.y + 32), types: [.leftMouseUp]) }
            }
        case "simdrop": // simdrop=路径1,路径2>目标文件夹：按真实放下的同一条路径处理这些路径（用来模拟 SwiftUI 给出的副本）
            let parts = arg.split(separator: ">").map(String.init)
            if parts.count == 2 {
                ws.activePane.acceptDrop(DropReader.Contents(files: parts[0].split(separator: ",").map { URL(fileURLWithPath: String($0)) }),
                                         into: URL(fileURLWithPath: parts[1]), forceCopy: false, dragged: DragSource.current)
            }
        case "droppb": // droppb=目标文件夹：把拖动剪贴板里此刻的文件路径按真实放下的路径处理（dragfrom 之后使用）
            let urls = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            print("DROPPB \(urls.map(\.path))")
            ws.activePane.acceptDrop(DropReader.Contents(files: urls), into: URL(fileURLWithPath: arg), forceCopy: false, dragged: DragSource.current)
        case "promisedrop", "imagedrop": // promisedrop=x,y：把一个文件承诺（或图片内容）放到窗口中的这一点，走 SwiftUI 的真实放入路径
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2, let window = ws.mainWindow { FakeDrop.perform(at: CGPoint(x: xy[0], y: xy[1]), in: window, promise: parts[0] == "promisedrop") }
        case "band": // band=x1,y1,x2,y2：按住从一点拖到另一点（框选），打印选中了什么
            let v = arg.split(separator: ",").compactMap { Double($0) }
            guard v.count == 4 else { break }
            click(at: CGPoint(x: v[0], y: v[1]), types: [.leftMouseDown])
            for i in 1...8 { click(at: CGPoint(x: v[0] + (v[2] - v[0]) * Double(i) / 8, y: v[1] + (v[3] - v[1]) * Double(i) / 8), types: [.leftMouseDragged]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                print("BAND \(ws.activePane.selectedItems.map(\.name).sorted())"); fflush(stdout)
                click(at: CGPoint(x: v[2], y: v[3]), types: [.leftMouseUp])
            }
        case "card": print("CARD active=\(SidebarCard.isActive) wrapper=\(ws.mainWindow.flatMap { SidebarCard.sidebarWrapper(in: $0) }.map { "\($0.className) \($0.frame)" } ?? "nil")")
        case "ops": // 打印正在进行的文件操作
            print("OPS \(FileOperationCenter.shared.operations.map { "\($0.title) visible=\($0.isVisible) \($0.progress.completed)/\($0.progress.total) \($0.progress.currentName)" })")
        case "cancelops": FileOperationCenter.shared.cancelAll()
        case "quit": NSApp.terminate(nil)
        case "closewindow": ws.mainWindow?.performClose(nil)
        case "commands": // 打印文件命令现在能不能用
            print("COMMANDS accepts=\(ws.acceptsFileCommands) key=\(NSApp.keyWindow?.title ?? "nil")")
            for top in NSApp.mainMenu?.items ?? [] {
                top.submenu?.update()
                for item in top.submenu?.items ?? [] where ["Duplicate", "New Folder", "复制副本", "新建文件夹"].contains(item.title) {
                    print("COMMAND \(item.title) enabled=\(item.isEnabled)")
                }
            }
        case "opensettings":
            if let menu = NSApp.mainMenu?.items.first?.submenu, let i = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) { menu.performActionForItem(at: i) }
        case "arrow": // arrow=down 或 arrow=shift+up：经面板的键盘移动
            let shift = arg.hasPrefix("shift+"), dir = String(arg.split(separator: "+").last ?? "")
            ws.activePane.moveSelection(dx: dir == "left" ? -1 : dir == "right" ? 1 : 0, dy: dir == "up" ? -1 : dir == "down" ? 1 : 0, extend: shift)
        case "click": // click=x,y（窗口内容坐标，左上角为原点，单位 pt）
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2 { click(at: CGPoint(x: xy[0], y: xy[1])) }
        case "rightclick": // rightclick=x,y（同 click）：弹出右键菜单，之后用 menudump / menuclose 检查与关闭
            watchMenus()
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2 { click(at: CGPoint(x: xy[0], y: xy[1]), types: [.rightMouseDown, .rightMouseUp]) }
        case "menushot": // menushot=路径前缀：截下本进程高于普通层级的窗口（弹出的菜单不在 NSApp.windows 里）
            let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let pid = Int(ProcessInfo.processInfo.processIdentifier)
            guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { break }
            let create = unsafeBitCast(sym, to: CreateImage.self)
            for info in infos where info[kCGWindowOwnerPID as String] as? Int == pid && (info[kCGWindowLayer as String] as? Int ?? 0) > 0 {
                guard let number = info[kCGWindowNumber as String] as? Int,
                      let image = create(.null, 1 << 3, UInt32(number), 1 << 0)?.takeRetainedValue() else { continue }
                print("MENUSHOT \(number) layer=\(info[kCGWindowLayer as String] ?? "-") \(image.width)x\(image.height)")
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: "\(arg)-\(number).png"))
            }
        case "menudump": if let trackedMenu { dumpMenu(trackedMenu, depth: 0) } else { print("MENU none") }
        case "menukey": // menukey=d|r，多个字符依次按下（下箭头、右箭头），用于展开子菜单
            for c in arg {
                c == "d" ? key(125, "\u{F701}") : key(124, "\u{F703}")
            }
        case "menuclose": trackedMenu?.cancelTracking()
        case "menupick": // menupick=标题：执行菜单（或其子菜单）里的这一项，与真实点击走同一个动作
            trackedMenu?.update()
            if let menu = trackedMenu, let i = menu.items.firstIndex(where: { $0.title == arg }) {
                print("MENUPICK \(arg)")
                menu.cancelTracking()
                menu.performActionForItem(at: i)
                break
            }
            for item in trackedMenu?.items ?? [] {
                guard let sub = item.submenu else { continue }
                sub.update()
                if let i = sub.items.firstIndex(where: { $0.title == arg }) {
                    print("MENUPICK \(item.title) > \(arg)")
                    trackedMenu?.cancelTracking()
                    sub.performActionForItem(at: i)
                    break
                }
            }
        case "reload": ws.activePane.reload()
        case "up": ws.activePane.goUp()
        case "opensel": ws.activePane.openSelection()
        case "movesel": FileOps.move(ws.activePane.selectedURLs, to: URL(fileURLWithPath: arg)) { ws.activePane.reload() }
        case "dropsel": FileOps.drop(ws.activePane.selectedURLs, into: URL(fileURLWithPath: arg)) { ws.activePane.reload() }
        case "evictsel": FileOps.evictFromCloud(ws.activePane.selectedURLs) { ws.activePane.reload() }
        case "downloadsel": FileOps.downloadFromCloud(ws.activePane.selectedURLs) { ws.activePane.reload() }
        case "cloudstate": print("CLOUDSTATE \(ws.activePane.selectedItems.map { String(describing: $0.cloudStatus) })")
        case "cmdkey": // cmdkey=x 或 cmdkey=opt+v：经事件队列发送 ⌘ 组合键（走 InputRouter 与菜单的真实路径）
            let opt = arg.hasPrefix("opt+"), ch = String(arg.last ?? "c")
            let codes: [String: UInt16] = ["a": 0, "c": 8, "v": 9, "x": 7]
            if let window = ws.mainWindow {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: opt ? [.command, .option] : [.command],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false,
                                                keyCode: codes[ch] ?? 8) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
        case "editmenuitem": // editmenuitem=标题：执行“编辑”菜单里的这一项（相当于用鼠标点菜单）
            for top in NSApp.mainMenu?.items ?? [] {
                guard let menu = top.submenu else { continue }
                menu.update()
                if let i = menu.items.firstIndex(where: { $0.title == arg }) {
                    print("EDITMENU \(top.title) > \(arg)")
                    menu.performActionForItem(at: i)
                    break
                }
            }
        case "pb": print("PB files=\(FileOps.pasteboardFileURLs().map(\.lastPathComponent)) cut=\(FileOps.pasteboardIsCut)")
        case "sel": print("SEL \(ws.activePane.selectedItems.map(\.name).sorted()) scroll=\(ws.activePane.scrollTarget?.lastPathComponent ?? "-")")
        case "focussearch": ws.activePane.requestSearchFocus()
        case "responder": print("RESPONDER \(String(describing: ws.mainWindow?.firstResponder.map { type(of: $0) }))")
        case "items": // 打印条目名称、大小与日期（检查实时刷新）
            for item in ws.activePane.items { print("IT \(item.name) size=\(item.size.map(String.init) ?? "-") date=\(Int(item.date?.timeIntervalSince1970 ?? 0))") }
        case "drophit": // drophit=x,y（窗口内容坐标，左上角为原点）：打印该点作为拖放落点时放进的文件夹
            let xy = arg.split(separator: ",").compactMap { Double($0) }
            if xy.count == 2 {
                let pane = ws.activePane
                let local = CGPoint(x: xy[0] - pane.dropAreaOrigin.x, y: xy[1] - pane.dropAreaOrigin.y)
                print("DROPHIT \(arg) -> \(pane.dropFolder(at: local)?.lastPathComponent ?? "(当前文件夹)")")
            }
        case "frames": // 打印格子与路径栏的位置
            let pane = ws.activePane
            print("ORIGIN \(pane.dropAreaOrigin)")
            for (u, f) in pane.cellFrames.sorted(by: { $0.key.path < $1.key.path }) { print("CELL \(u.lastPathComponent) \(f)") }
            for (u, f) in pane.crumbFrames.sorted(by: { $0.key.path < $1.key.path }) { print("CRUMB \(u.lastPathComponent) \(f.frame)") }
        case "clouds": print("CLOUDS \(SidebarStore.shared.cloud.map(\.title))")
        case "subfolders": ws.activePane.searchScope = .subfolders
        case "state": // 打印当前位置、面包屑、选择与条目（名称 | 种类 | 真实路径）
            let pane = ws.activePane
            print("STATE at=\(pane.location.title) crumbs=\(pane.breadcrumbs.map(\.title)) sel=\(pane.selectedItems.map(\.displayName)) count=\(pane.items.count)")
            for item in pane.items where item.isAppLibrary || pane.items.count < 12 {
                print("ITEM \(item.displayName) | \(item.kind) | lib=\(item.isAppLibrary) | \(item.url.path)")
            }
        case "windows":
            for w in NSApp.windows where w.isVisible { print("WINDOW \(w.className) \(w.title) \(w.frame)") }
        case "sharetime": // 打印取得共享方式的耗时
            let urls = ws.activePane.selectedURLs
            let start = Date()
            let services = ShareCatalog.services(for: urls)
            print("SHARETIME \(Int(Date().timeIntervalSince(start) * 1000))ms \(urls.count) urls -> \(services.map(\.menuItemTitle))")
        case "type": (ws.mainWindow?.firstResponder as? NSTextView)?.insertText(arg, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "selectall": (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
        case "enter": key(36, "\r")
        case "esc": key(53, "\u{1b}")
        case "tbdown", "tbup":
            // 模拟全屏工具栏随菜单栏滑下/收回
            if let tb = NSApp.windows.first(where: { $0.className.contains("ToolbarFullScreen") }) {
                tb.setFrameOrigin(NSPoint(x: tb.frame.minX, y: tb.frame.minY + (parts[0] == "tbdown" ? -30 : 30)))
            }
        default: break
        }
    }

    /// 让 SwiftUI 立即应用状态变化并完成布局与绘制
    private static func forceLayout() {
        guard let window = WorkspaceState.shared.mainWindow, let content = window.contentView else { return }
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
    }

    private static var trackedMenu: NSMenu?
    private static var menuObserver: NSObjectProtocol?

    private static func watchMenus() {
        guard menuObserver == nil else { return }
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            let menu = note.object as? NSMenu
            MainActor.assumeIsolated { trackedMenu = menu }
        }
    }

    private static func dumpMenu(_ menu: NSMenu, depth: Int) {
        menu.update()
        for item in menu.items {
            let size = item.image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "-"
            let shown = if #available(macOS 27, *) { item.preferredImageVisibility == .visible } else { true }
            print("MENU \(String(repeating: "  ", count: depth))\(item.isSeparatorItem ? "---" : item.title) img=\(size) shown=\(shown) enabled=\(item.isEnabled)")
            if let sub = item.submenu { dumpMenu(sub, depth: depth + 1) }
        }
    }

    private static func click(at p: CGPoint, types: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp]) {
        guard let window = WorkspaceState.shared.mainWindow, let content = window.contentView else { return }
        let location = NSPoint(x: p.x, y: content.bounds.height - p.y)
        for type in types {
            if let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    /// 正在编辑的文本框里光标的位置（选中一段时取刚移动的那一端），以及它是否看得见
    private static func caretState() -> (location: Int, x: CGFloat, visible: NSRect, shown: Bool)? {
        guard let editor = WorkspaceState.shared.mainWindow?.firstResponder as? NSTextView else { return nil }
        let selection = editor.selectedRange()
        let location = selection.location == lastSelection.location ? NSMaxRange(selection) : selection.location
        lastSelection = selection
        // 按文字宽度算：光标在看不见的地方时 firstRect 不可用
        let before = editor.attributedString().attributedSubstring(from: NSRange(location: 0, length: location)).size().width
        let total = editor.attributedString().size().width
        let slack = editor.alignment == .center ? max(0, (editor.bounds.width - total) / 2) : 0
        let x = editor.convert(NSPoint(x: slack + (editor.textContainer?.lineFragmentPadding ?? 0) + before, y: 0), to: nil).x
        let visible = editor.convert(editor.visibleRect, to: nil)
        return (location, x, visible, x >= visible.minX - 1 && x <= visible.maxX + 2)
    }

    private static var lastSelection = NSRange()

    private static func printCaret() {
        guard let caret = caretState(), let editor = WorkspaceState.shared.mainWindow?.firstResponder as? NSTextView else { print("CARET no editor"); return }
        print("CARET at=\(caret.location) sel=\(editor.selectedRange()) x=\(Int(caret.x)) visible=\(Int(caret.visible.minX))...\(Int(caret.visible.maxX)) shown=\(caret.shown) clip=\(editor.superview?.bounds ?? .zero)")
    }

    private static func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) {
        guard let window = WorkspaceState.shared.mainWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    /// 打印侧边栏分栏的视图层级与 frame。
    private static func dumpSidebar() {
        guard let window = WorkspaceState.shared.mainWindow else { return }
        print("SIDEBAR fullscreen=\(window.styleMask.contains(.fullScreen)) window=\(window.frame) safe=\(window.contentView?.safeAreaInsets ?? .init())")
        var stack: [NSView] = [window.contentView].compactMap { $0 }
        while let view = stack.popLast() {
            if let split = view as? NSSplitView, let c = split.delegate as? NSSplitViewController, let item = c.splitViewItems.first {
                print("  split frame=\(split.frame) fullHeight=\(item.allowsFullHeightLayout) behavior=\(item.behavior.rawValue)")
                var chain: NSView? = item.viewController.view
                while let v = chain, v !== split { print("  ^ \(v.className) \(v.frame)"); chain = v.superview }
                for sub in split.subviews {
                    print("  split.sub \(sub.className) \(sub.frame) layer=\(sub.layer.map { String(describing: type(of: $0)) } ?? "-")")
                    for s2 in sub.subviews { print("     - \(s2.className) \(s2.frame)") }
                }
                for sub in split.subviews where sub.className.contains("SplitViewItemViewWrapper") {
                    for glass in sub.subviews.compactMap({ $0 as? NSGlassEffectView }) {
                        print("  WRAPPER clips=\(sub.layer?.masksToBounds ?? false) clipsToBounds=\(sub.clipsToBounds) split.clips=\(split.clipsToBounds) window.opaque=\(window.isOpaque) bg=\(window.backgroundColor)")
                        print("  GLASS frame=\(glass.frame) corner=\(glass.cornerRadius) style=\(glass.style.rawValue) tint=\(String(describing: glass.tintColor)) clips=\(glass.layer?.masksToBounds ?? false)")
                        for c in sub.constraints where c.firstItem === glass || c.secondItem === glass {
                            print("    \(c)")
                        }
                    }
                }
                print("  split.superview chain:")
                var up: NSView? = split.superview
                while let v = up { print("  v \(v.className) \(v.frame)"); up = v.superview }
                var inner: [(NSView, Int)] = [(item.viewController.view.superview ?? item.viewController.view, 0)]
                while let (v, d) = inner.popLast(), d < 5 {
                    print("  \(String(repeating: "  ", count: d))\(v.className) \(v.frame) inWindow=\(v.convert(v.bounds, to: nil))")
                    inner.append(contentsOf: v.subviews.map { ($0, d + 1) })
                }
                break
            }
            stack.append(contentsOf: view.subviews)
        }
        fflush(stdout)
    }

    /// 打印所有窗口中与标题栏/分隔线相关的视图，用于排查。
    private static func dump() {
        for window in NSApp.windows {
            print("WINDOW \(window.className) visible=\(window.isVisible) frame=\(window.frame) sep=\(window.titlebarSeparatorStyle.rawValue)")
            var views: [(NSView, Int)] = [(window.contentView?.superview ?? window.contentView, 0)].compactMap { v, d in v.map { ($0, d) } }
            while let (view, depth) = views.popLast() {
                let name = view.className
                if let split = view as? NSSplitView, let c = split.delegate as? NSSplitViewController {
                    print("  SPLIT items=\(c.splitViewItems.map { $0.titlebarSeparatorStyle.rawValue })")
                }
                if ["Separator", "Titlebar", "Baseline", "Toolbar", "Line", "ScrollPocket", "EdgeEffect"].contains(where: name.contains) {
                    print("  \(String(repeating: " ", count: depth))\(name) frame=\(view.frame) hidden=\(view.isHidden) alpha=\(view.alphaValue)")
                }
                views.append(contentsOf: view.subviews.map { ($0, depth + 1) })
            }
        }
        fflush(stdout)
    }

    private static func capture(_ path: String) {
        guard let window = WorkspaceState.shared.mainWindow else { return }
        capture(window, to: path)
        for (i, other) in NSApp.windows.enumerated() where other !== window && other.isVisible && other.frame.width > 50 {
            capture(other, to: path.replacingOccurrences(of: ".png", with: "-w\(i).png"))
        }
    }

    private static func capture(_ window: NSWindow, to path: String) {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let create = unsafeBitCast(sym, to: CreateImage.self)
        // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue() else {
            NSLog("Pathfinder snapshot failed")
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// 记录一段时间内每帧的时间戳，统计掉帧。
@MainActor
final class FrameMeter: NSObject {
    static let shared = FrameMeter()
    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    private var label = ""

    func start(label: String) {
        self.label = label
        stamps = []
        link?.invalidate()
        guard let view = WorkspaceState.shared.mainWindow?.contentView else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { self.finish() }
    }

    @objc private func tick(_ link: CADisplayLink) { stamps.append(link.timestamp) }

    private func finish() {
        let nominal = link.map { $0.targetTimestamp - $0.timestamp } ?? (1.0 / 60)
        link?.invalidate()
        link = nil
        let gaps = zip(stamps.dropFirst(), stamps).map { $0 - $1 }
        let dropped = gaps.filter { $0 > nominal * 1.5 }.count
        let worst = (gaps.max() ?? 0) * 1000
        let visible = WorkspaceState.shared.mainWindow?.occlusionState.contains(.visible) ?? false
        print(String(format: "FRAMES %@ frames=%d nominal=%.1fms dropped=%d worst=%.1fms visible=%@ appActive=%@", label, stamps.count, nominal * 1000, dropped, worst, visible ? "yes" : "no", NSApp.isActive ? "yes" : "no"))
    }
}
#endif
