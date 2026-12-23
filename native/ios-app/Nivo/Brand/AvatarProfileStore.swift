import Foundation
import Observation
import UIKit

/// Stores the assistant's customizable display name and optional user-selected avatar image
/// (Today AI style). Images live on disk in the app's Documents folder, never in UserDefaults.
@MainActor
@Observable
final class AvatarProfileStore {
    static let shared = AvatarProfileStore()
    static let defaultName = "Nivo"

    private static let nameKey = "assistant.profile.displayName"
    private static let avatarFilename = "nivo-avatar.jpg"

    var displayName: String {
        didSet {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.nameKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.nameKey)
            }
        }
    }

    private(set) var customImage: UIImage?

    var effectiveName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultName : trimmed
    }

    private let avatarURL: URL

    init(documentsDirectory: URL? = nil) {
        let docs = documentsDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.avatarURL = docs.appendingPathComponent(Self.avatarFilename)
        self.displayName = UserDefaults.standard.string(forKey: Self.nameKey) ?? Self.defaultName
        if let data = try? Data(contentsOf: avatarURL), let image = UIImage(data: data) {
            self.customImage = image
        }
    }

    func saveAvatar(_ image: UIImage) {
        guard let data = Self.croppedSquareJPEG(image) else { return }
        do {
            try FileManager.default.createDirectory(
                at: avatarURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: avatarURL, options: .atomic)
            customImage = UIImage(data: data)
        } catch {
            AppLog.shared.add("avatar", "save failed: \(error.localizedDescription)")
        }
    }

    func resetAvatar() {
        try? FileManager.default.removeItem(at: avatarURL)
        customImage = nil
    }

    private static func croppedSquareJPEG(_ image: UIImage, side: CGFloat = 512) -> Data? {
        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let minSide = min(srcSize.width, srcSize.height)
        let origin = CGPoint(x: (srcSize.width - minSide) / 2, y: (srcSize.height - minSide) / 2)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let rendered = renderer.image { _ in
            let scale = side / minSide
            let drawRect = CGRect(
                x: -origin.x * scale,
                y: -origin.y * scale,
                width: srcSize.width * scale,
                height: srcSize.height * scale
            )
            image.draw(in: drawRect)
        }
        return rendered.jpegData(compressionQuality: 0.86)
    }
}
