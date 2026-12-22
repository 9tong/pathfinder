import SwiftUI

@main
struct PathfinderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var workspace = WorkspaceState.shared
    @State private var sidebar = SidebarStore.shared

    var body: some Scene {
        Window("Pathfinder", id: "main") {
            MainView()
                .environment(workspace)
                .environment(sidebar)
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified)
        .commands { PathfinderCommands(workspace: workspace, sidebar: sidebar) }

        Settings {
            SettingsView()
                .environment(workspace)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // 在窗口出现前应用保存的外观，避免启动时闪一下
        MainActor.assumeIsolated { AppAppearance.saved.apply() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated {
            InputRouter.shared.install()
            DragSource.install()
            MenuIcons.install()
            #if DEBUG
            DebugSnapshot.startIfRequested()
            #endif
        }
    }

    /// 关窗时还有文件操作在进行：让它在后台做完，再自行退出。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            guard FileOperationCenter.shared.isBusy else { return true }
            FileOperationCenter.shared.whenIdle { Self.quitIfNoWindow() }
            return false
        }
    }

    /// 直接退出会留下拷贝到一半的文件，所以先问。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let center = FileOperationCenter.shared
            guard center.isBusy else { return .terminateNow }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "还有文件操作没有完成")
            alert.informativeText = String(localized: "停止时，已经完成的部分会保留，正在处理的那一项会清理掉，不留下不完整的文件。")
            alert.addButton(withTitle: String(localized: "完成后退出"))
            alert.addButton(withTitle: String(localized: "停止并退出"))
            alert.addButton(withTitle: String(localized: "取消")).keyEquivalent = "\u{1b}"
            FileOps.show(alert) { response in
                switch response {
                case .alertFirstButtonReturn:
                    center.whenIdle { NSApp.terminate(nil) }
                case .alertSecondButtonReturn:
                    center.cancelAll()
                    center.whenIdle { NSApp.terminate(nil) }
                default:
                    break
                }
            }
            return .terminateCancel
        }
    }

    @MainActor
    private static func quitIfNoWindow() {
        // 正在说明哪些项目没做成：等用户看完
        if NSApp.modalWindow != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { quitIfNoWindow() }
        } else if WorkspaceState.shared.mainWindow?.isVisible != true {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - 菜单命令

/// 焦点在文字上（输入框、可选中的文字）或不在主窗口时，把标准的编辑动作交给响应链；否则执行文件操作。
@MainActor
private func editCommand(_ textAction: Selector, files: () -> Void) {
    let ws = WorkspaceState.shared
    // 应用不在前台时（例如从程序坞的菜单操作）没有 keyWindow，以主窗口为准
    if let key = NSApp.keyWindow ?? ws.mainWindow, key !== ws.mainWindow || key.firstResponder is NSText {
        NSApp.sendAction(textAction, to: nil, from: nil)
    } else if ws.sheet != nil {
        NSApp.sendAction(textAction, to: nil, from: nil)
    } else {
        files()
    }
}

struct PathfinderCommands: Commands {
    let workspace: WorkspaceState
    let sidebar: SidebarStore

    private var pane: PaneState { workspace.activePane }

    var body: some Commands {
        // “编辑”菜单的剪切/拷贝/粘贴/全选：正在输入文字（或焦点不在主窗口）时照常作用于文字，否则作用于文件
        CommandGroup(replacing: .pasteboard) {
            Button("剪切") { editCommand(#selector(NSText.cut(_:))) { pane.cutSelectionToPasteboard() } }
                .keyboardShortcut("x")
            Button("拷贝") { editCommand(#selector(NSText.copy(_:))) { pane.copySelectionToPasteboard() } }
                .keyboardShortcut("c")
            Button("粘贴") { editCommand(#selector(NSText.paste(_:))) { pane.paste(move: false) } }
                .keyboardShortcut("v")
            Button("移动项目到这里") { editCommand(#selector(NSText.paste(_:))) { pane.paste(move: true) } }
                .keyboardShortcut("v", modifiers: [.command, .option])
            Button("全选") { editCommand(#selector(NSText.selectAll(_:))) { pane.selectAll() } }
                .keyboardShortcut("a")
        }

        CommandGroup(after: .newItem) {
            Group {
                Button("新建文件夹") { pane.newFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("打开") { pane.openSelection() }
                    .keyboardShortcut("o")
                Button("快速查看") { workspace.toggleQuickLook() }
                    .keyboardShortcut("y")
                Button("显示简介") { workspace.showInfo() }
                    .keyboardShortcut("i")
                Button("重命名…") { pane.beginRenameSelection() }
                Button("复制副本") { FileOps.duplicate(pane.selectedURLs) { pane.reload() } }
                    .keyboardShortcut("d")
                Button("压缩所选项目") { FileOps.compress(pane.selectedURLs) { pane.reload() } }
                Divider()
                Button("移到废纸篓（⌘⌫）") { pane.trashSelection() }
                Button("立即删除…（⌥⌘⌫）") { pane.deleteSelectionImmediately() }
                Button("清倒废纸篓…") { FileOps.emptyTrash() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
            }
            .disabled(!workspace.acceptsFileCommands)
        }

        CommandGroup(before: .toolbar) {
            ForEach(Array(ViewMode.allCases.enumerated()), id: \.element) { index, mode in
                Toggle(mode.title, isOn: Binding(get: { pane.viewMode == mode }, set: { _ in pane.viewMode = mode }))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Divider()
            Menu("面板布局") {
                ForEach(Array(PaneLayout.allCases.enumerated()), id: \.element) { index, layout in
                    Button(layout.title) { withAnimation(.smooth(duration: 0.35)) { workspace.layout = layout } }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                }
            }
            Button("切换到下一个面板") { workspace.cycleActivePane(backwards: false) }
                .keyboardShortcut("`", modifiers: [.control])
            Divider()
            Menu("外观") {
                ForEach(AppAppearance.allCases) { option in
                    Toggle(option.label, isOn: Binding(get: { workspace.appearance == option },
                                                      set: { _ in workspace.appearance = option }))
                }
            }
            Toggle("显示隐藏文件", isOn: Binding(get: { workspace.showHidden }, set: { workspace.showHidden = $0 }))
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Toggle("文件夹置顶", isOn: Binding(get: { workspace.foldersFirst }, set: { workspace.foldersFirst = $0 }))
            Button("刷新") { pane.reload() }
                .keyboardShortcut("r")
            Button("搜索") { pane.requestSearchFocus() }
                .keyboardShortcut("f")
                .disabled(!workspace.acceptsFileCommands)
            Divider()
        }

        CommandMenu("前往") {
            Group {
                Button("返回") { pane.goBack() }.keyboardShortcut("[")
                Button("前进") { pane.goForward() }.keyboardShortcut("]")
                Button("上层文件夹（⌘↑）") { pane.goUp() }
                Divider()
                Button("最近使用") { pane.navigate(to: .recents) }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button("文稿") { pane.navigate(to: .folder(KnownPlaces.documents)) }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("桌面") { pane.navigate(to: .folder(KnownPlaces.desktop)) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("下载") { pane.navigate(to: .folder(KnownPlaces.downloads)) }.keyboardShortcut("l", modifiers: [.command, .option])
                Button("个人") { pane.navigate(to: .folder(KnownPlaces.home)) }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("应用程序") { pane.navigate(to: .folder(KnownPlaces.applications)) }.keyboardShortcut("a", modifiers: [.command, .shift])
                if KnownPlaces.iCloudAvailable {
                    Button("iCloud 云盘") { pane.navigate(to: .folder(KnownPlaces.iCloudDrive)) }.keyboardShortcut("i", modifiers: [.command, .shift])
                }
                ForEach(sidebar.cloud.filter { $0.location.url.map(CloudStorage.isRoot) == true }) { entry in
                    Button(entry.title) { pane.navigate(to: entry.location) }
                }
                Button("废纸篓") { pane.navigate(to: .folder(KnownPlaces.trash)) }
                Divider()
                Button("前往文件夹…") { workspace.sheet = .goToFolder(paneID: workspace.activePaneID) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .disabled(!workspace.acceptsFileCommands)
        }
    }
}
