import XCTest
@testable import Nivo

/// The local file index is the gate between the owner's folders and the chat: a file can be
/// offered only after a completed build that saw it, and only the files that build recorded.
@MainActor
final class LocalFileIndexTests: XCTestCase {
    private var folder: URL!
    private var storeURL: URL!

    override func setUp() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-file-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = root
        // Keep the snapshot outside the scanned root so the index never lists its own store.
        storeURL = root.appendingPathComponent("store/LocalFileIndex.json")
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Helpers

    private func makeRoot() throws -> URL {
        let root = folder.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, to name: String, in root: URL) throws {
        try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: Tests

    func testNothingIsSearchableBeforeTheIndexIsBuilt() throws {
        let root = try makeRoot()
        try write("Quarterly budget plan", to: "budget.md", in: root)

        let index = LocalFileIndex(storeURL: storeURL)

        XCTAssertFalse(index.hasIndex)
        XCTAssertTrue(index.search("budget").isEmpty, "A file on disk must not be offered before a build")
    }

    func testIndexFindsOnlyBuiltFiles() async throws {
        let root = try makeRoot()
        try write("Quarterly budget plan", to: "notes.md", in: root)
        try write("id,total", to: "data.csv", in: root)

        let index = LocalFileIndex(storeURL: storeURL)
        await index.rebuild(roots: [root])

        XCTAssertTrue(index.hasIndex)
        XCTAssertEqual(index.files.count, 2)
        let matches = index.search("budget")
        XCTAssertEqual(matches.map(\.name), ["notes.md"])
        XCTAssertTrue(matches.first?.snippet.localizedCaseInsensitiveContains("budget") == true)
    }

    func testAFileAddedAfterTheBuildIsNotReturnedUntilRebuilt() async throws {
        let root = try makeRoot()
        try write("first file", to: "first.txt", in: root)

        let index = LocalFileIndex(storeURL: storeURL)
        await index.rebuild(roots: [root])
        XCTAssertEqual(index.search("first").map(\.name), ["first.txt"])

        try write("late secret", to: "late.txt", in: root)
        XCTAssertTrue(index.search("late").isEmpty, "A file added after the build must not be offered")

        await index.rebuild(roots: [root])
        XCTAssertEqual(index.search("late").map(\.name), ["late.txt"])
    }

    func testUnsupportedFormatIsFoundByNameOnly() async throws {
        let root = try makeRoot()
        try write("meeting notes about the harbor", to: "journal.md", in: root)
        // A format Nivo cannot read: bytes that would match a term if they were read as text.
        let binary = Data("hiddenbinaryterm".utf8) + Data([0x00, 0x01, 0xFF])
        try binary.write(to: root.appendingPathComponent("photo.bin"))

        let index = LocalFileIndex(storeURL: storeURL)
        await index.rebuild(roots: [root])

        XCTAssertEqual(index.search("harbor").map(\.name), ["journal.md"])
        XCTAssertEqual(index.search("photo").map(\.name), ["photo.bin"])
        XCTAssertTrue(index.search("hiddenbinaryterm").isEmpty,
                      "An unreadable format is found by its name, never by its bytes")
    }

    func testTheIndexIsRestoredFromItsStore() async throws {
        let root = try makeRoot()
        try write("Quarterly budget plan", to: "notes.md", in: root)

        let index = LocalFileIndex(storeURL: storeURL)
        await index.rebuild(roots: [root])
        XCTAssertTrue(index.hasIndex)
        let count = index.files.count

        // A second index over the same store must load the saved snapshot.
        let restored = LocalFileIndex(storeURL: storeURL)
        XCTAssertTrue(restored.hasIndex)
        XCTAssertEqual(restored.files.count, count)
        XCTAssertEqual(restored.search("budget").map(\.name), ["notes.md"])
    }
}
