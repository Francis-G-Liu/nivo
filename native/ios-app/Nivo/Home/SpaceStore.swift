import Foundation
import Observation
import SwiftUI

/// What a space is about: the one thing its one sentence is for. It picks the card's symbol and its
/// colours. The mapping is Nivo's own and is only a look: the space still runs its sentence.
enum SpaceKind: String, Codable, CaseIterable {
    case timer, weather, message, photo, bell, app, note, sparkles

    var symbol: String {
        switch self {
        case .timer: "timer"
        case .weather: "cloud.sun"
        case .message: "message"
        case .photo: "photo"
        case .bell: "bell"
        case .app: "app.badge"
        case .note: "note.text"
        case .sparkles: "sparkles"
        }
    }

    /// The two ends of the card's gradient, in Nivo's blue family with one accent per kind.
    var colors: [Color] {
        switch self {
        case .timer: [Color(hex: 0x6C80F0), Color(hex: 0x4878F6)]
        case .weather: [Color(hex: 0x3A8CFE), Color(hex: 0x8AC8FF)]
        case .message: [Color(hex: 0x1FB86A), Color(hex: 0x6ED9A0)]
        case .photo: [Color(hex: 0xFFB020), Color(hex: 0xFFD280)]
        case .bell: [Color(hex: 0xE5484D), Color(hex: 0xFF9A9D)]
        case .app: [Color(hex: 0x0F2172), Color(hex: 0x3A8CFE)]
        case .note: [Color(hex: 0x5F676C), Color(hex: 0x9AA1AD)]
        case .sparkles: [Color(hex: 0x0177FD), Color(hex: 0x4AB2F7)]
        }
    }

    /// The kind a sentence is about, by the words people use. First match wins; anything else is a
    /// sparkle card, so a space is never without a look.
    static func detect(_ text: String) -> SpaceKind {
        let lower = text.lowercased()
        let table: [(SpaceKind, [String])] = [
            (.timer, ["计时", "番茄", "专注", "倒计时", "timer", "focus", "pomodoro"]),
            (.weather, ["天气", "下雨", "气温", "预报", "weather", "forecast", "rain"]),
            (.message, ["消息", "短信", "回复", "发给", "message", "text", "reply"]),
            (.photo, ["相册", "截图", "照片", "图片", "photo", "screenshot", "picture"]),
            (.bell, ["闹钟", "提醒", "通知", "alarm", "remind", "notification"]),
            (.app, ["打开", "启动", "切换", "open ", "launch", "switch to"]),
            (.note, ["记下", "笔记", "剪贴板", "备忘", "note", "clipboard", "remember"]),
        ]
        for (kind, words) in table where words.contains(where: { lower.contains($0) }) { return kind }
        return .sparkles
    }
}

/// A space: one sentence saved as a card, run again in a tap. It is not a program Nivo builds; it is a
/// request kept ready, sent into the chat exactly as written.
struct HomeSpace: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var prompt: String
    var kind: SpaceKind = .sparkles
    var favorite = false
    var createdAt = Date()
    var lastRun: Date?
    var runs = 0
}

/// The owner's spaces (Home › Spaces), kept on this iPhone as JSON. Everything is local.
@MainActor @Observable
final class SpaceStore {
    static let shared = SpaceStore()
    static let key = "home.spaces"

    private(set) var spaces: [HomeSpace] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let isSample: Bool

    init(defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.defaults = defaults
        isSample = sample ?? defaults.bool(forKey: "nivoHomeSample")
        if isSample { spaces = Self.sample } else { load() }
    }

    /// Favourites first, then the most recently run (or made); ties keep the list's order.
    var ordered: [HomeSpace] {
        spaces.sorted { a, b in
            if a.favorite != b.favorite { return a.favorite }
            return (a.lastRun ?? a.createdAt) > (b.lastRun ?? b.createdAt)
        }
    }

    var favorites: [HomeSpace] { ordered.filter(\.favorite) }

    // MARK: Changing

    /// Makes a card from a sentence. The title is its first line, shortened; the editor can rename it.
    @discardableResult
    func create(_ prompt: String, title: String? = nil) -> HomeSpace? {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let name = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.shortTitle(clean)
        let space = HomeSpace(title: name, prompt: clean, kind: SpaceKind.detect(clean))
        spaces.append(space)
        save()
        return space
    }

    func update(_ id: UUID, title: String, prompt: String) {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        spaces[index].title = cleanTitle.isEmpty ? Self.shortTitle(clean) : cleanTitle
        spaces[index].prompt = clean
        spaces[index].kind = SpaceKind.detect(clean)
        save()
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[index].favorite.toggle()
        save()
    }

    func markRun(_ id: UUID) {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[index].lastRun = Date()
        spaces[index].runs += 1
        save()
    }

    func delete(_ id: UUID) {
        spaces.removeAll { $0.id == id }
        save()
    }

    /// The first line of a sentence, at most 18 characters, for a card that has no name yet.
    static func shortTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 18 else { return trimmed }
        return String(trimmed.prefix(18)) + "…"
    }

    // MARK: Keeping

    private func load() {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([HomeSpace].self, from: data) else { return }
        spaces = decoded
    }

    private func save() {
        guard !isSample, let data = try? JSONEncoder().encode(spaces) else { return }
        defaults.set(data, forKey: Self.key)
    }

    private static var sample: [HomeSpace] {
        [
            HomeSpace(title: AppLocalization.text(LocalizedStringResource("Morning briefing")),
                      prompt: AppLocalization.text(LocalizedStringResource("Tell me the weather and today’s first meeting.")),
                      kind: .weather, favorite: true, lastRun: Date().addingTimeInterval(-3600), runs: 4),
            HomeSpace(title: AppLocalization.text(LocalizedStringResource("Focus hour")),
                      prompt: AppLocalization.text(LocalizedStringResource("Turn on Do Not Disturb and start a 25-minute timer.")),
                      kind: .timer, lastRun: Date().addingTimeInterval(-86_400), runs: 2),
            HomeSpace(title: AppLocalization.text(LocalizedStringResource("Share the day’s screenshots")),
                      prompt: AppLocalization.text(LocalizedStringResource("Save today’s screenshots into a new album.")),
                      kind: .photo, runs: 0),
        ]
    }
}
