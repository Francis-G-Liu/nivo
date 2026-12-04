import Foundation
import Observation
import SwiftUI

/// The colour of an idea's icon: Nivo's four semantic colours, each with its soft ground.
enum IdeaTint: String, CaseIterable {
    case blue, green, amber, red

    var color: Color {
        switch self {
        case .blue: Tint.blueText
        case .green: Tint.greenInk
        case .amber: Tint.amberInk
        case .red: Tint.redInk
        }
    }

    var soft: Color {
        switch self {
        case .blue: Tint.blueSoft
        case .green: Tint.greenSoft
        case .amber: Tint.amberSoft
        case .red: Tint.redSoft
        }
    }
}

/// One idea on the Ideas page: something Nivo can really do on this iPhone, with the sentence it would
/// send. The words are localized at the moment they are shown, and the prompt is what the chat gets.
struct IdeaItem: Identifiable, Equatable {
    var id: String
    var symbol: String
    var tint: IdeaTint
    var title: LocalizedStringResource
    var summary: LocalizedStringResource
    var prompt: LocalizedStringResource

    static func == (lhs: IdeaItem, rhs: IdeaItem) -> Bool { lhs.id == rhs.id }
}

/// The ideas the app ships with. They are Nivo's own capabilities said as everyday requests: look at
/// the screen, do something on it, check the phone. Nothing here needs a server or another app.
enum HomeIdeas {
    static let all: [IdeaItem] = [
        IdeaItem(id: "notifications", symbol: "bell.badge", tint: .amber,
                 title: LocalizedStringResource("Tidy today’s notifications"),
                 summary: LocalizedStringResource("Look through what came in and keep the ones that matter."),
                 prompt: LocalizedStringResource("Look through today’s notifications and tell me which ones matter.")),
        IdeaItem(id: "screenshot", symbol: "photo.on.rectangle", tint: .blue,
                 title: LocalizedStringResource("Save the last screenshot"),
                 summary: LocalizedStringResource("Put the most recent screenshot into Photos."),
                 prompt: LocalizedStringResource("Save my most recent screenshot to Photos.")),
        IdeaItem(id: "focus", symbol: "moon.zzz", tint: .blue,
                 title: LocalizedStringResource("Turn on Do Not Disturb"),
                 summary: LocalizedStringResource("Quiet the iPhone for the next hour."),
                 prompt: LocalizedStringResource("Turn on Do Not Disturb for one hour.")),
        IdeaItem(id: "screen", symbol: "eye", tint: .green,
                 title: LocalizedStringResource("Tell me what’s on screen"),
                 summary: LocalizedStringResource("Nivo looks at the current screen and explains it."),
                 prompt: LocalizedStringResource("Look at my screen and tell me what’s here.")),
        IdeaItem(id: "message", symbol: "message", tint: .green,
                 title: LocalizedStringResource("Send a message for me"),
                 summary: LocalizedStringResource("Write and send it, and ask you before it goes."),
                 prompt: LocalizedStringResource("Send a message to my most recent contact saying I’m on my way.")),
        IdeaItem(id: "weather", symbol: "cloud.sun", tint: .blue,
                 title: LocalizedStringResource("Check tomorrow’s weather"),
                 summary: LocalizedStringResource("Find the forecast and say if you need an umbrella."),
                 prompt: LocalizedStringResource("Check the weather for tomorrow and tell me if I need an umbrella.")),
        IdeaItem(id: "alarm", symbol: "alarm", tint: .amber,
                 title: LocalizedStringResource("Set an alarm"),
                 summary: LocalizedStringResource("Seven thirty tomorrow morning, from a sentence."),
                 prompt: LocalizedStringResource("Set an alarm for 7:30 tomorrow morning.")),
        IdeaItem(id: "remember", symbol: "bookmark", tint: .amber,
                 title: LocalizedStringResource("Remember a preference"),
                 summary: LocalizedStringResource("Keep it in Memory so Nivo knows it next time."),
                 prompt: LocalizedStringResource("Remember that I prefer tea over coffee.")),
        IdeaItem(id: "clipboard", symbol: "doc.on.clipboard", tint: .green,
                 title: LocalizedStringResource("Read my clipboard"),
                 summary: LocalizedStringResource("Summarize what was last copied."),
                 prompt: LocalizedStringResource("Read what’s on my clipboard and summarize it.")),
        IdeaItem(id: "battery", symbol: "battery.75percent", tint: .red,
                 title: LocalizedStringResource("Report the battery"),
                 summary: LocalizedStringResource("The charge left and what is using it."),
                 prompt: LocalizedStringResource("How’s my battery, and what’s using it?")),
    ]

    static func idea(_ id: String) -> IdeaItem? { all.first { $0.id == id } }
}

/// The ideas the owner kept (Home › Ideas › Saved, and the Library). Only the ids are stored; the
/// words come from the catalog, so they follow the app's language.
@MainActor @Observable
final class IdeaStore {
    static let shared = IdeaStore()
    static let key = "home.ideas.saved"

    private(set) var savedIDs: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let isSample: Bool

    init(defaults: UserDefaults = .standard, sample: Bool? = nil) {
        self.defaults = defaults
        isSample = sample ?? defaults.bool(forKey: "nivoHomeSample")
        if isSample {
            savedIDs = ["screen", "remember"]
        } else if let stored = defaults.stringArray(forKey: Self.key) {
            savedIDs = Set(stored)
        }
    }

    func isSaved(_ idea: IdeaItem) -> Bool { savedIDs.contains(idea.id) }

    func toggle(_ idea: IdeaItem) {
        if savedIDs.contains(idea.id) { savedIDs.remove(idea.id) } else { savedIDs.insert(idea.id) }
        save()
    }

    /// The saved ideas, in the catalog's order.
    var saved: [IdeaItem] { HomeIdeas.all.filter { savedIDs.contains($0.id) } }

    private func save() {
        guard !isSample else { return }
        defaults.set(Array(savedIDs).sorted(), forKey: Self.key)
    }
}
