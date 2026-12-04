import Foundation
import Observation
import PDFKit

/// One file in the owner's local-file index. Only files that were present when the index was last
/// built are here, so a file the owner never indexed can never be offered to the chat.
struct LocalIndexedFile: Codable, Identifiable, Hashable, Sendable {
    /// Stable between builds: the root's path plus the file's relative path.
    let id: String
    let name: String
    /// The path inside its root folder, shown to the owner and searched.
    let path: String
    /// The name of the folder the owner added.
    let root: String
    let modified: Date
    let bytes: Int
    /// Text read from the file when Nivo can read it; empty for formats it cannot read.
    var text: String
}

/// A folder the owner added in Settings › Local Files. Its bookmark keeps access across launches;
/// the owner may have chosen it in another app's document picker (iCloud Drive, On My iPhone).
struct LocalIndexRoot: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var bookmark: Data
}

/// One search result, with a short piece of the matching text.
struct LocalFileMatch: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let root: String
    let modified: Date
    let bytes: Int
    let snippet: String
}

/// The owner's local files, indexed on this iPhone so the chat can search them. The index is the
/// gate: `search` answers only from `files`, which exist only after a build, so a file that was never
/// indexed cannot be returned. Nothing leaves the phone; the index is a JSON file in Application
/// Support and the files are read through security-scoped bookmarks.
@MainActor
@Observable
final class LocalFileIndex {
    static let shared = LocalFileIndex()
    nonisolated static let changed = Notification.Name("nivo.localfiles.changed")

    enum Phase: Equatable {
        case notBuilt
        case building
        case ready
        case failed(String)
    }

    private(set) var roots: [LocalIndexRoot]
    private(set) var files: [LocalIndexedFile]
    private(set) var builtAt: Date?
    private(set) var phase: Phase

    /// True once a build finished: only then may the chat search the local files.
    var hasIndex: Bool { builtAt != nil }

    private let storeURL: URL

    // MARK: Building

    /// The formats whose text Nivo reads into the index. File names are indexed for every file; a
    /// format not listed here is still found by its name and folder, never by contents.
    nonisolated static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "mdown", "json", "jsonl", "csv", "tsv", "xml", "yaml", "yml",
        "html", "htm", "css", "js", "jsx", "ts", "tsx", "swift", "py", "rb", "go", "rs", "java", "kt",
        "c", "h", "m", "mm", "cpp", "hpp", "sh", "bash", "zsh", "log", "toml", "ini", "conf", "sql",
    ]
    nonisolated static let maxFiles = 5_000
    nonisolated static let maxTextReadBytes = 8 * 1024 * 1024
    nonisolated static let maxTextCharacters = 32_000

    init(storeURL: URL = LocalFileIndex.defaultStoreURL) {
        self.storeURL = storeURL
        if let data = try? Data(contentsOf: storeURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            roots = snapshot.roots
            files = snapshot.files
            builtAt = snapshot.builtAt
            phase = snapshot.builtAt == nil ? .notBuilt : .ready
        } else {
            roots = []
            files = []
            builtAt = nil
            phase = .notBuilt
        }
    }

    nonisolated static var defaultStoreURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nivo", isDirectory: true)
            .appendingPathComponent("LocalFileIndex.json")
    }

    /// Adds a folder the owner picked in the document picker and keeps access to it across launches.
    func addRoot(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        guard !roots.contains(where: { $0.bookmark == bookmark }) else { return }
        roots.append(LocalIndexRoot(id: UUID(), name: url.lastPathComponent, bookmark: bookmark))
        save()
    }

    func removeRoot(_ id: UUID) {
        roots.removeAll { $0.id == id }
        save()
    }

    /// Reads every indexed folder again. Called after adding a folder and from Rebuild Index.
    func rebuild() async {
        guard !roots.isEmpty else {
            files = []
            builtAt = Date()
            phase = .ready
            save()
            return
        }
        phase = .building
        var opened: [(url: URL, scoped: Bool)] = []
        var urls: [URL] = []
        for root in roots {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: root.bookmark, options: [],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            opened.append((url, url.startAccessingSecurityScopedResource()))
            urls.append(url)
        }
        defer {
            for entry in opened where entry.scoped { entry.url.stopAccessingSecurityScopedResource() }
        }
        let scanned = await Task.detached(priority: .userInitiated) { Self.scan(urls) }.value
        files = scanned
        builtAt = Date()
        phase = .ready
        save()
    }

    /// A build over explicit folders, for unit tests that do not go through the document picker.
    func rebuild(roots urls: [URL]) async {
        phase = .building
        let scanned = await Task.detached(priority: .userInitiated) { Self.scan(urls) }.value
        files = scanned
        builtAt = Date()
        phase = .ready
        save()
    }

    // MARK: Searching

    /// The indexed files that match every word of the query. Empty before the first build, and empty
    /// for a file that was added after the last build: only indexed files are returned.
    func search(_ query: String, limit: Int = 8) -> [LocalFileMatch] {
        guard hasIndex else { return [] }
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }
        let limit = min(max(limit, 1), 20)
        var hits: [(file: LocalIndexedFile, score: Int)] = []
        for file in files {
            let name = file.name.lowercased()
            let path = file.path.lowercased()
            let text = file.text.lowercased()
            var score = 0
            var matchesAll = true
            for term in terms {
                if name.contains(term) { score += 8 }
                else if path.contains(term) { score += 4 }
                else if text.contains(term) { score += 1 }
                else { matchesAll = false; break }
            }
            if matchesAll { hits.append((file, score)) }
        }
        return hits.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.file.modified > $1.file.modified
        }.prefix(limit).map { hit in
            LocalFileMatch(id: hit.file.id, name: hit.file.name, path: hit.file.path, root: hit.file.root,
                           modified: hit.file.modified, bytes: hit.file.bytes,
                           snippet: Self.snippet(in: hit.file.text, terms: terms))
        }
    }

    // MARK: Reading the folders

    nonisolated static func scan(_ roots: [URL]) -> [LocalIndexedFile] {
        var out: [LocalIndexedFile] = []
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            while let url = enumerator.nextObject() as? URL {
                if out.count >= maxFiles { break }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true, values.isHidden != true else { continue }
                let bytes = values.fileSize ?? 0
                let relative = relativePath(of: url, in: root)
                let id = root.standardizedFileURL.path + "/" + relative
                guard seen.insert(id).inserted else { continue }
                let text = bytes <= maxTextReadBytes ? text(of: url) : ""
                out.append(LocalIndexedFile(id: id, name: url.lastPathComponent, path: relative,
                                            root: root.lastPathComponent,
                                            modified: values.contentModificationDate ?? .distantPast,
                                            bytes: bytes, text: text))
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    nonisolated static func relativePath(of url: URL, in root: URL) -> String {
        let rootParts = root.standardizedFileURL.pathComponents
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > rootParts.count else { return url.lastPathComponent }
        return parts.dropFirst(rootParts.count).joined(separator: "/")
    }

    /// Text for the index: a PDF's text, or a bounded piece of a UTF-8 document. Formats Nivo cannot
    /// read answer an empty string, so they are found by name only.
    nonisolated static func text(of url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let document = PDFDocument(url: url), let string = document.string else { return "" }
            return String(string.prefix(maxTextCharacters))
        }
        guard textExtensions.contains(ext) else { return "" }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxTextCharacters * 4), !data.isEmpty else { return "" }
        guard let string = String(data: data, encoding: .utf8) else { return "" }
        return String(string.prefix(maxTextCharacters))
    }

    private nonisolated static func snippet(in text: String, terms: [String]) -> String {
        guard !text.isEmpty else { return "" }
        var range: Range<String.Index>?
        for term in terms {
            if let found = text.range(of: term, options: .caseInsensitive) { range = found; break }
        }
        guard let match = range else { return "" }
        let start = text.index(match.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 160, limitedBy: text.endIndex) ?? text.endIndex
        return text[start..<end]
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Saving

    private struct Snapshot: Codable {
        var roots: [LocalIndexRoot]
        var files: [LocalIndexedFile]
        var builtAt: Date?
    }

    private func save() {
        let snapshot = Snapshot(roots: roots, files: files, builtAt: builtAt)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let directory = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: .atomic)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
