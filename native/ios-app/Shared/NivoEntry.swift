// Talk to Nivo from outside the app: the Action Button, Control Center, the Lock Screen, Shortcuts,
// Siri and Spotlight. In both the app and the widget extension, because a control's action has to be
// in both; it always runs in the app (`openAppWhenRun`).
import AppIntents
import Observation

/// What a system entry asked Nivo to show. The intent only records it; RootView takes it when its
/// scene is up, so a cold launch, Nivo in the background and Nivo in front all go the same way.
@MainActor
@Observable
final class NivoEntry {
    enum Request { case talk, show }

    static let shared = NivoEntry()
    private(set) var pending: Request?
    @ObservationIgnored private var askedAt = Date.distantPast

    func ask(_ request: Request) {
        pending = request
        askedAt = .now
    }

    /// A Talk request that waited more than a few seconds only shows the chat: the microphone starts
    /// on a press, never later on its own.
    func take() -> Request? {
        defer { pending = nil }
        if pending == .talk, Date.now.timeIntervalSince(askedAt) > 15 { return .show }
        return pending
    }
}

/// Opens Nivo's chat and starts voice there. A task Nivo is already doing is shown, not interrupted.
/// A tool for Siri AI in the app only (NIVO_SIRI_TOOLS is never set for the widget extension, which
/// carries this intent for its control): see SendTaskToNivoIntent.
struct TalkToNivoIntent: AppIntent {
    static let title = LocalizedStringResource("Talk to Nivo", table: "Entry")
    static let description = IntentDescription(LocalizedStringResource("Opens Nivo and starts talking. If Nivo is doing a task, it shows that task and leaves it running.", table: "Entry"))
    static let openAppWhenRun = true
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        NivoEntry.shared.ask(.talk)
        return .result()
    }
}

#if NIVO_SIRI_TOOLS
// A tool for Siri AI. This is what @AppIntent(.tool) adds, written out: the macro needs iOS 27.3,
// and Nivo runs from iOS 18, so only the conformance is limited to 27.3 and the intent stays
// available (with its App Shortcut and control) on earlier versions.
@available(iOS 27.3, *)
extension TalkToNivoIntent: ToolIntent {}
#endif
