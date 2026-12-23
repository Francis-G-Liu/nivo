import Foundation

/// The Nivo Loopback shortcut's listener lives in `HistoryReconnect`, which Screen History, Setup and
/// the loopback prompt share. One listener only: both answered on 127.0.0.1:47690, so two would fight
/// over the port. This name stays for the views that came with the guided Setup port.
typealias LoopbackShortcut = HistoryReconnect

extension HistoryReconnect {
    static let recoveryReturn = URL(string: "nivo://loopback-recovery")!

    static var recoveryRun: URL {
        var components = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")!
        components.queryItems = [
            URLQueryItem(name: "name", value: "Nivo Loopback"),
            URLQueryItem(name: "x-success", value: recoveryReturn.absoluteString),
            URLQueryItem(name: "x-cancel", value: recoveryReturn.absoluteString),
            URLQueryItem(name: "x-error", value: recoveryReturn.absoluteString),
        ]
        return components.url!
    }

    /// The signed shortcut file for the owner to add, noted as shown and as theirs.
    func take(model: AppModel) -> URL? {
        let file = take()
        listen(true, model: model)
        return file
    }

    /// Listens at launch once the owner has the shortcut that can be run at any time.
    func start(model: AppModel) {
        guard canRun else { return }
        listen(true, model: model)
    }
}
