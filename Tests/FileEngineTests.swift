import Foundation
import Testing

@Suite struct TransferTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    @Test func copyingAFolderIntoItselfIsRefused() throws {
        let folder = try box.folder("a/b").deletingLastPathComponent()
        try box.file("a/f.txt")
        for target in [folder, folder.appendingPathComponent("b")] {
            let outcome = FileEngine.transfer(.copy, [folder], to: target)
            #expect(outcome.failures.first?.error as? FileEngineError == .folderIntoItself("a"))
        }
        #expect(box.names(folder) == ["b", "f.txt"])
        #expect(box.names(folder.appendingPathComponent("b")).isEmpty)
    }

    /// 通过符号链接绕回自己里面也要拦住
    @Test func copyingIntoItselfThroughALinkIsRefused() throws {
        let folder = try box.folder("a")
        let link = box.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(FileEngine.transfer(.copy, [folder], to: link).failures.count == 1)
        #expect(box.names(folder).isEmpty)
    }

    @Test func aSimilarlyNamedSiblingIsNotInsideTheFolder() throws {
        let folder = try box.folder("a"), sibling = try box.folder("ab")
        #expect(FileEngine.transfer(.copy, [folder], to: sibling).failures.isEmpty)
        #expect(box.names(sibling) == ["a"])
    }

    @Test func oneFailureDoesNotStopTheRest() throws {
        let a = try box.file("a.txt"), c = try box.file("c.txt"), out = try box.folder("out")
        let missing = box.root.appendingPathComponent("b.txt")
        let outcome = FileEngine.transfer(.copy, [a, missing, c], to: out)
        #expect(box.names(out) == ["a.txt", "c.txt"])
        #expect(outcome.failures.map(\.url) == [missing])
        #expect(outcome.change.placed.count == 2)
    }

    @Test func conflictPolicies() throws {
        let new = try box.file("new/f.txt", "new"), out = try box.folder("out")
        let existing = try box.file("out/f.txt", "old")
        #expect(FileEngine.conflicts([new], in: out) == [new])

        #expect(FileEngine.transfer(.copy, [new], to: out, policy: .skip).change.isEmpty)
        #expect(box.text(existing) == "old")

        FileEngine.transfer(.copy, [new], to: out, policy: .keepBoth)
        #expect(box.names(out) == ["f 2.txt", "f.txt"])
        #expect(box.text(existing) == "old")

        let replaced = FileEngine.transfer(.move, [new], to: out, policy: .replace)
        box.track(replaced.change)
        #expect(box.text(existing) == "new")
        #expect(!FileEngine.exists(new))

        // 撤销：新的回到原处，被替换的从废纸篓里放回来
        let undone = FileEngine.revert(replaced.change)
        #expect(undone.outcome.failures.isEmpty)
        #expect(box.text(existing) == "old")
        #expect(box.text(new) == "new")
    }

    /// 一批里的两个同名项目：后一个不能把前一个替换或跳过
    @Test func sameNameWithinOneBatchKeepsBoth() throws {
        let a = try box.file("1/f.txt", "1"), b = try box.file("2/f.txt", "2")
        for policy in [FileEngine.ConflictPolicy.replace, .skip] {
            let out = try box.folder("out-\(policy)")
            FileEngine.transfer(.copy, [a, b], to: out, policy: policy)
            #expect(box.names(out) == ["f 2.txt", "f.txt"])
        }
    }

    /// 把 x/x 移到上一层并选“替换”：不能把装着它的文件夹先扔掉
    @Test func replacingAFolderThatContainsTheSourceKeepsBoth() throws {
        let inner = try box.file("x/x/f.txt", "inner").deletingLastPathComponent()
        let outcome = FileEngine.transfer(.move, [inner], to: box.root, policy: .replace)
        box.track(outcome.change)
        #expect(outcome.failures.isEmpty)
        #expect(box.names() == ["x", "x 2"])
        #expect(box.text(box.root.appendingPathComponent("x 2/f.txt")) == "inner")
    }

    @Test func copyInPlaceMakesACopyAndMoveInPlaceDoesNothing() throws {
        let f = try box.file("f.txt")
        #expect(FileEngine.transfer(.move, [f], to: box.root).change.isEmpty)
        #expect(FileEngine.transfer(.copy, [f], to: box.root).change.placed.count == 1)
        #expect(box.names().count == 2)
    }

    @Test func copyKeepsLinksAttributesAndDates() throws {
        let f = try box.file("src/f.txt", "hello"), src = f.deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(atPath: src.appendingPathComponent("link").path, withDestinationPath: "f.txt")
        setxattr(f.path, "com.example.tag", "v", 1, 0, 0)
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: date, .posixPermissions: 0o640], ofItemAtPath: f.path)
        let out = try box.folder("out")
        #expect(FileEngine.transfer(.copy, [src], to: out).failures.isEmpty)
        let copy = out.appendingPathComponent("src/f.txt")
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attributes[.modificationDate] as? Date == date)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
        #expect(getxattr(copy.path, "com.example.tag", nil, 0, 0, 0) == 1)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: out.appendingPathComponent("src/link").path) == "f.txt")
    }

    @Test func undoThenRedoAMove() throws {
        let f = try box.file("f.txt"), out = try box.folder("out")
        let moved = FileEngine.transfer(.move, [f], to: out)
        let undone = FileEngine.revert(moved.change)
        #expect(FileEngine.exists(f))
        FileEngine.revert(undone.outcome.change)
        #expect(!FileEngine.exists(f))
        #expect(box.names(out) == ["f.txt"])
    }

    @Test func importedFilesAreTrashedOnUndo() throws {
        let f = try box.file("staging/photo.png"), out = try box.folder("out")
        let imported = FileEngine.transfer(.importing, [f], to: out)
        #expect(box.names(out) == ["photo.png"])
        let undone = FileEngine.revert(imported.change)
        box.track(undone.outcome.change)
        #expect(box.names(out).isEmpty)
        #expect(!FileEngine.exists(f))
    }
}

@Suite(.serialized) struct OtherVolumeTests {
    let box: Sandbox
    let volume: TestVolume
    init() throws {
        box = try Sandbox()
        volume = try TestVolume(in: box, megabytes: 200)
    }

    @Test func movingToAnotherVolumeReportsProgressAndRemovesTheOriginal() throws {
        let f = try box.file("d/f.txt", String(repeating: "x", count: 50_000)), d = f.deletingLastPathComponent()
        #expect(!FileEngine.isSameVolume(d, volume.url))
        let control = OperationControl()
        let outcome = FileEngine.transfer(.move, [d], to: volume.url, control: control)
        #expect(outcome.failures.isEmpty)
        #expect(!FileEngine.exists(d))
        #expect(box.text(volume.url.appendingPathComponent("d/f.txt"))?.count == 50_000)
        #expect(control.progress.total == 50_000)
        #expect(control.progress.completed == 50_000)
        #expect(FileEngine.revert(outcome.change).outcome.failures.isEmpty)
        #expect(box.text(f)?.count == 50_000)
    }

    @Test func cancellingRemovesThePartialCopyAndKeepsTheOriginal() async throws {
        let big = box.root.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: big.path, contents: Data(count: 150_000_000))
        let control = OperationControl(), target = volume.url
        let running = Task.detached { FileEngine.transfer(.move, [big], to: target, control: control) }
        while control.progress.completed == 0 { try await Task.sleep(for: .milliseconds(1)) }
        control.cancel()
        let outcome = await running.value
        #expect(outcome.isCancelled)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.change.isEmpty)
        #expect(FileEngine.exists(big))
        #expect(!FileEngine.exists(target.appendingPathComponent("big.bin")))
    }

    @Test func runningOutOfSpaceLeavesNothingBehind() throws {
        let big = box.root.appendingPathComponent("big.bin"), small = try box.file("small.txt")
        FileManager.default.createFile(atPath: big.path, contents: Data(count: 230_000_000))
        let outcome = FileEngine.transfer(.copy, [big, small], to: volume.url)
        #expect((outcome.failures.first?.error as? NSError)?.code == NSFileWriteOutOfSpaceError)
        #expect(outcome.failures.count == 1)
        #expect(!FileEngine.exists(volume.url.appendingPathComponent("big.bin")))
        #expect(FileEngine.exists(volume.url.appendingPathComponent("small.txt")))
    }
}

@Suite struct ArchiveTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    private func entries(_ archive: URL) throws -> [String] {
        let out = try box.folder("listing-\(UUID().uuidString)")
        try FileEngine.runTool("/usr/bin/ditto", ["-x", "-k", archive.path, out.path])
        return box.names(out).filter { $0 != "__MACOSX" }
    }

    @Test func namesStartingWithADashAreIncluded() throws {
        let urls = try [box.file("d/-notes.txt"), box.file("d/b.txt"), box.file("d/--help")]
        let outcome = FileEngine.compress(urls)
        #expect(outcome.failures.isEmpty)
        #expect(try entries(#require(outcome.change.placed.first)) == ["--help", "-notes.txt", "b.txt"])
    }

    @Test func aSingleFileIsNotWrappedInItsFolder() throws {
        let archive = try #require(FileEngine.compress([box.file("docs/b.txt")]).change.placed.first)
        #expect(try entries(archive) == ["b.txt"])
    }

    @Test func aSingleFolderKeepsItsName() throws {
        let folder = try box.file("docs/b.txt").deletingLastPathComponent()
        let archive = try #require(FileEngine.compress([folder]).change.placed.first)
        #expect(try entries(archive) == ["docs"])
    }

    @Test func aFailedUnzipLeavesNothingBehind() throws {
        let archive = try #require(FileEngine.compress([box.file("d/b.txt", String(repeating: "abc123", count: 5000))]).change.placed.first)
        let data = try Data(contentsOf: archive)
        try data.prefix(data.count / 2).write(to: archive)
        let outcome = FileEngine.decompress(archive)
        #expect(outcome.failures.count == 1)
        #expect(box.names(archive.deletingLastPathComponent()) == ["b.txt", "b.txt.zip"])
    }

    @Test func unzipRoundTrip() throws {
        let f = try box.file("d/b.txt", "hello")
        let archive = try #require(FileEngine.compress([f]).change.placed.first)
        let restored = try #require(FileEngine.decompress(archive).change.placed.first)
        #expect(restored.lastPathComponent == "b 2.txt")
        #expect(box.text(restored) == "hello")
    }

    /// 错误输出超过管道容量（64 KB）时不能互相等死
    @Test(.timeLimit(.minutes(1))) func aToolWithLotsOfErrorOutputDoesNotHang() {
        #expect(throws: FileEngineError.self) {
            try FileEngine.runTool("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' e >&2; exit 3"])
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancellingStopsTheTool() async {
        let control = OperationControl()
        let running = Task.detached { try FileEngine.runTool("/bin/sleep", ["50"], control: control) }
        try? await Task.sleep(for: .milliseconds(200))
        control.cancel()
        let result = await running.result
        #expect(throws: CancellationError.self) { try result.get() }
    }
}
