import AppIntents

/// For a shortcut the owner builds around it (issue 484): iOS refuses a new local connection while
/// cellular is the iPhone's way out, and accepts one with no cellular at all. A shortcut turns
/// Cellular Data (or Airplane Mode) off, runs this, and turns it back on: the connection opened in
/// between stays open on cellular. The answer says whether a read came through, so the shortcut can
/// wait for it and not guess a delay.
struct ReconnectNivoIntent: AppIntent {
    static let title = LocalizedStringResource("Reconnect Nivo", table: "Entry")
    static let description = IntentDescription(LocalizedStringResource("Nivo opens its connection to this iPhone again and says whether it worked. The Nivo Loopback shortcut uses it to repair the loopback.", table: "Entry"))
    static let openAppWhenRun = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard let app = AskNivo.app else {
            AppLog.shared.add("loopback", "reconnect from a shortcut: Nivo was not ready")
            return .result(value: false)
        }
        let connected = await HistoryCollector.shared.reconnect(app, by: "the Reconnect Nivo action")
        return .result(value: connected)
    }
}
