import Foundation
import Testing
import UniformTypeIdentifiers

@Suite struct DragCopyTests {
    let box: Sandbox
    init() throws { box = try Sandbox() }

    @Test func aCopyIsMappedBackToItsOriginal() throws {
        let original = try box.file("work/image.png", "same")
        let copy = try box.file("com.apple.SwiftUI.Drag-1/image.png", "same")
        let (urls, copies) = DragCopies.resolve([copy], originals: [original])
        #expect(urls == [original])
        #expect(copies == [copy])
    }

    /// 从别的应用拖来的同名文件：不能换成以前从这里拖过的那个
    @Test func anotherAppsFileWithTheSameNameIsLeftAlone() throws {
        let original = try box.file("work/image.png", "mine")
        let foreign = try box.file("com.apple.SwiftUI.Drag-2/image.png", "something else entirely")
        let (urls, copies) = DragCopies.resolve([foreign], originals: [original])
        #expect(urls == [foreign])
        #expect(copies.isEmpty)
    }

    @Test func sameNamesFromDifferentFoldersEachMapOnce() throws {
        let originals = try [box.file("a/f", "1"), box.file("b/f", "2")]
        let copies = try [box.file("com.apple.SwiftUI.Drag-3/f", "1"), box.file("com.apple.SwiftUI.Drag-4/f", "2")]
        #expect(Set(DragCopies.resolve(copies, originals: originals).urls) == Set(originals))
    }

    @Test func ordinaryFilesAreNeverRemapped() throws {
        let original = try box.file("a/f", "1"), other = try box.file("b/f", "1")
        #expect(DragCopies.resolve([other], originals: [original]).urls == [other])
    }
}

@Suite struct DropReaderTests {
    @Test func namesFromOtherApps() {
        let file = URL(fileURLWithPath: "/tmp/ABC.jpeg")
        #expect(DropReader.fileName(suggested: "海边", file: file, type: .jpeg) == "海边.jpeg")
        #expect(DropReader.fileName(suggested: "海边.jpeg", file: file, type: .jpeg) == "海边.jpeg")
        #expect(DropReader.fileName(suggested: "海边.JPG", file: file, type: .jpeg) == "海边.JPG")
        #expect(DropReader.fileName(suggested: "../a/b", file: file, type: .jpeg) == "ABC.jpeg")
        #expect(DropReader.fileName(suggested: nil, file: file, type: .jpeg) == "ABC.jpeg")
        #expect(DropReader.fileName(suggested: "a/b:c", file: file, type: .jpeg) == "a-b-c.jpeg")
    }

    @Test @MainActor func readsFilesAndImageData() async throws {
        let box = try Sandbox()
        let file = try box.file("a.txt")
        let image = NSItemProvider(item: Data([1, 2, 3]) as NSData, typeIdentifier: UTType.png.identifier)
        image.suggestedName = "图"
        let contents = await DropReader.read([NSItemProvider(object: file as NSURL), image, NSItemProvider(object: "text" as NSString)]).value
        #expect(contents.files.map(\.path) == [file.path])
        #expect(contents.received.map(\.lastPathComponent) == ["图.png"])
        #expect(contents.received.first.flatMap { try? Data(contentsOf: $0) } == Data([1, 2, 3]))
        #expect(contents.unreadable == 1)
        if let staging = contents.staging { try FileManager.default.removeItem(at: staging) }
    }
}
