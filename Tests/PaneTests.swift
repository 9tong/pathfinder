import AppKit
import Testing

@Suite(.serialized) @MainActor struct PaneTests {
    let box: Sandbox
    let pane: PaneState

    init() throws {
        box = try Sandbox()
        pane = PaneState(id: 99, defaultLocation: .folder(box.root))
        pane.location = .folder(box.root)
    }

    private func names() -> [String] { pane.items.map(\.name) }

    @Test func aDeletedFolderDoesNotKeepShowingItsFiles() async throws {
        let folder = try box.file("open/a.txt").deletingLastPathComponent()
        pane.navigate(to: .folder(folder))
        #expect(await eventually { names() == ["a.txt"] })
        try FileManager.default.removeItem(at: folder)
        #expect(await eventually { pane.items.isEmpty })
        #expect(await eventually { pane.loadError == .notFound(folder) })

        pane.goToNearestExistingFolder()
        #expect(pane.currentFolder?.path == box.root.path)
    }

    @Test func newFilesAppearByThemselves() async throws {
        try box.file("a.txt")
        pane.start()
        #expect(await eventually { names() == ["a.txt"] })
        try box.file("b.txt")
        #expect(await eventually { names() == ["a.txt", "b.txt"] })
    }

    /// “最近使用”的结果晚到时，不能混进刚打开的文件夹
    @Test func lateRecentsDoNotLandInTheNextFolder() async throws {
        let stray = try box.file("elsewhere/stray.txt")
        let folder = try box.file("open/a.txt").deletingLastPathComponent()
        pane.location = .recents
        // 数量多，转换得慢，一定在文件夹读完之后才到
        pane.ingest(Array(repeating: stray, count: 4000)) { $0.folderItems = $1 }
        pane.navigate(to: .folder(folder))
        #expect(await eventually { names() == ["a.txt"] })
        try await Task.sleep(for: .seconds(1.5))
        #expect(names() == ["a.txt"])
    }

    @Test func shiftArrowShrinksTheSelectionOnTheWayBack() async throws {
        for name in ["a", "b", "c", "d"] { try box.file(name) }
        pane.viewMode = .list
        pane.start()
        #expect(await eventually { pane.items.count == 4 })
        pane.selectAndReveal(pane.items[1].url)
        let selected = { pane.selectedItems.map(\.name) }
        pane.moveSelection(dx: 0, dy: 1, extend: true)
        pane.moveSelection(dx: 0, dy: 1, extend: true)
        #expect(selected() == ["b", "c", "d"])
        pane.moveSelection(dx: 0, dy: -1, extend: true)
        #expect(selected() == ["b", "c"])
        for _ in 0..<2 { pane.moveSelection(dx: 0, dy: -1, extend: true) }
        #expect(selected() == ["a", "b"])
    }

    @Test func lastOpenedIsOnlyLookedUpWhenNeeded() {
        pane.setSort(.name)
        #expect(!pane.needsLastOpened)
        pane.setShowsLastOpenedColumn(true)
        #expect(pane.needsLastOpened)
        pane.setShowsLastOpenedColumn(false)
        pane.setSort(.dateLastOpened)
        #expect(pane.needsLastOpened)
        pane.setSort(.name)
    }

    @Test func history() {
        var history = NavigationHistory()
        let a = Location.folder(URL(fileURLWithPath: "/a")), b = Location.folder(URL(fileURLWithPath: "/b"))
        history.leave(a)
        #expect(history.goBack(from: b) == a)
        #expect(history.goForward(from: a) == b)
        #expect(history.goForward(from: b) == nil)
        _ = history.goBack(from: b)
        history.leave(a)
        #expect(history.forward.isEmpty)
    }
}

@Suite(.serialized) @MainActor struct SidebarTests {
    @Test func favoritesOnUnpluggedDrivesSurvive() async {
        let d = UserDefaults.standard, keys = ["favorites", "recentFolders"]
        let saved = keys.map { d.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { d.set(value, forKey: key) } }
        let unplugged = "/Volumes/PathfinderTestNotMounted/Projects"
        d.set(["recents:", unplugged, "/Applications"], forKey: "favorites")
        d.set([unplugged], forKey: "recentFolders")

        let store = SidebarStore()
        store.recordVisit(URL(fileURLWithPath: "/Applications"))
        #expect(d.stringArray(forKey: "favorites") == ["recents:", unplugged, "/Applications"])
        #expect(await eventually { store.favoriteEntries.map(\.isAvailable) == [true, false, true] })
        #expect(await eventually { store.recentEntries.map(\.location.url?.path) == ["/Applications"] })
    }
}

@Suite @MainActor struct RubberBandTests {
    @Test func selection() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        #expect(RubberBand.selection(original: [], hits: [a], toggles: false) == [a])
        #expect(RubberBand.selection(original: [a], hits: [a, b], toggles: true) == [b])
        #expect(RubberBand.rect(from: CGPoint(x: 9, y: 2), to: CGPoint(x: 1, y: 5)) == CGRect(x: 1, y: 2, width: 8, height: 3))
    }
}

@Suite(.serialized) @MainActor struct OperationCenterTests {
    @Test func busyWhileRunningThenIdle() async {
        let center = FileOperationCenter.shared
        var idle = false
        let running = Task { await center.run("test") { control in
            while !control.isCancelled { usleep(1000) }
            return BatchOutcome(isCancelled: true)
        } }
        #expect(await eventually { center.isBusy })
        center.whenIdle { idle = true }
        #expect(await eventually { !center.visibleOperations.isEmpty })
        #expect(!idle)
        center.cancelAll()
        #expect(await running.value.isCancelled)
        #expect(await eventually { idle && !center.isBusy })
    }
}

@Suite @MainActor struct CommandTests {
    /// “设置”窗口在前时，⌘D、⇧⌘N 不能改动后面的文件
    @Test func fileCommandsOnlyWorkWhenTheMainWindowIsInFront() {
        let main = NSWindow(), settings = NSWindow()
        #expect(WorkspaceState.acceptsFileCommands(key: main, main: main))
        #expect(WorkspaceState.acceptsFileCommands(key: nil, main: main))
        #expect(!WorkspaceState.acceptsFileCommands(key: settings, main: main))
    }
}
