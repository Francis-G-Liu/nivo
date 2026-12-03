import CryptoKit
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Fetches the pictures and site icons a feed build cites. Pages only share https addresses; downloads
/// go through an ephemeral session with no cookies or persistent cache, are capped in size, downscaled
/// and kept in the feed's own cache folder. A picture that will not load is dropped; its story stays.
protocol FeedImageFilling: Sendable {
    func prepare(stories: [FeedStory], cache: URL) async -> [FeedStory]
}

struct FeedImages: FeedImageFilling {
    var session: URLSession

    init(session: URLSession = FeedImages.ephemeral) {
        self.session = session
    }

    static let ephemeral: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    func prepare(stories: [FeedStory], cache: URL = FeedPaths.images) async -> [FeedStory] {
        FeedPaths.prepare(cache)
        var prepared: [FeedStory] = []
        prepared.reserveCapacity(stories.count)
        for original in stories {
            var story = original
            var kept: [FeedImage] = []
            for image in original.images {
                if let existing = image.localFile, FileManager.default.fileExists(atPath: cache.appendingPathComponent(existing).path) {
                    kept.append(image)
                    continue
                }
                guard let file = await download(image.remoteURL, cache: cache, kind: .picture) else { continue }
                var updated = image
                updated.localFile = file
                kept.append(updated)
            }
            story.images = kept
            let available = Set(kept.map(\.id))
            story.body.removeAll { block in
                guard block.kind == .image, let id = block.imageID else { return false }
                return !available.contains(id)
            }
            if original.source.iconFile == nil,
               let iconURL = Self.iconAddress(for: original.source.url),
               let icon = await download(iconURL, cache: cache, kind: .icon) {
                story.source.iconFile = icon
            } else if let existing = original.source.iconFile,
                      !FileManager.default.fileExists(atPath: cache.appendingPathComponent(existing).path) {
                story.source.iconFile = nil
            }
            prepared.append(story)
        }

        let keptFiles = Set(prepared.flatMap { story -> [String] in
            story.images.compactMap(\.localFile) + [story.source.iconFile].compactMap { $0 }
        })
        Self.prune(cache: cache, keeping: keptFiles)
        return prepared
    }

    /// The site's own icon: the origin's touch icon.
    static func iconAddress(for pageURL: String) -> String? {
        guard let url = URL(string: pageURL), let scheme = url.scheme, let host = url.host else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.path = "/apple-touch-icon.png"
        return comps.url?.absoluteString
    }

    enum Kind { case picture, icon }

    private func download(_ address: String, cache: URL, kind: Kind) async -> String? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https",
              BrowserAddress.refusal(url) == nil else { return nil }
        let name = Self.fileName(address, kind: kind)
        let destination = cache.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) { return name }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= (kind == .picture ? 3_000_000 : 500_000),
              let encoded = Self.encode(data, kind: kind) else { return nil }
        FeedPaths.write(encoded, to: destination)
        return name
    }

    private static func fileName(_ address: String, kind: Kind) -> String {
        let digest = SHA256.hash(data: Data(address.utf8))
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return kind == .picture ? "p-\(prefix).jpg" : "icon-\(prefix).png"
    }

    static func encode(_ data: Data, kind: Kind) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let maxPixel = kind == .picture ? 1_200 : 128
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        let type = kind == .picture ? UTType.jpeg.identifier : UTType.png.identifier
        guard let destination = CGImageDestinationCreateWithData(output, type as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = kind == .picture
            ? [kCGImageDestinationLossyCompressionQuality: 0.82] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func load(_ file: String, cache: URL = FeedPaths.images) -> UIImage? {
        UIImage(contentsOfFile: cache.appendingPathComponent(file).path)
    }

    /// Keeps the folder under its ceiling: unreferenced pictures older than a month go first, then the
    /// oldest unreferenced ones, so the stories on screen never lose their pictures.
    static func prune(cache: URL, keeping: Set<String>, limit: Int = 60_000_000, now: Date = Date()) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: cache, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        var entries: [(url: URL, size: Int, date: Date)] = files.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate, let size = values.fileSize else { return nil }
            return (url, size, date)
        }
        for entry in entries where !keeping.contains(entry.url.lastPathComponent)
            && now.timeIntervalSince(entry.date) > 30 * 86_400 {
            try? manager.removeItem(at: entry.url)
        }
        entries = entries.filter { manager.fileExists(atPath: $0.url.path) }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            guard total > limit else { break }
            guard !keeping.contains(entry.url.lastPathComponent) else { continue }
            try? manager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

extension String {
    /// Whether this looks like an address the feed may load: public https only.
    var feedLoadable: Bool {
        guard let url = URL(string: self) else { return false }
        return url.scheme?.lowercased() == "https" && BrowserAddress.refusal(url) == nil
    }
}
