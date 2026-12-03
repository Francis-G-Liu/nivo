import Foundation
import Observation

/// The conversations the owner starred (Home › Library › Chats). Only the ids are kept; the sessions
/// themselves live in `SessionStore`, and one deleted there simply drops out of the library.
@MainActor @Observable
final class FavoriteSessions {
    static let shared = FavoriteSessions()
    static let key = "home.library.sessions"

    private(set) var ids: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let isSample: Bool

    init(defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.defaults = defaults
        isSample = sample ?? defaults.bool(forKey: "pokiHomeSample")
        if isSample {
            ids = []
        } else if let stored = defaults.stringArray(forKey: Self.key) {
            ids = Set(stored)
        }
    }

    func isFavorite(_ id: String) -> Bool { ids.contains(id) }

    func toggle(_ id: String) {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        save()
    }

    /// The starred sessions that still exist, newest first.
    var sessions: [SavedSession] {
        SessionStore.shared.listed.filter { ids.contains($0.id) }
    }

    private func save() {
        guard !isSample else { return }
        defaults.set(Array(ids).sorted(), forKey: Self.key)
    }
}
