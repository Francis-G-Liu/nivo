import Foundation
import Network
import SwiftUI

/// The ways a shortcut asks Nivo to open its connection again, and the note of the last time one did.
///
/// A shortcut that is shared as a link names the Reconnect Nivo action by the bundle id of the Nivo
/// it was made with, and every owner's Nivo has its own (the team is part of it), so the action is
/// missing on any other iPhone. A request to this iPhone itself has no such name in it: the shared
/// shortcut asks `http://127.0.0.1:47690/reconnect`, which answers `true` as soon as the tunnel opens
/// (at most a few seconds) and keeps trying in the background as the network changes. The address is the
/// iPhone's own, which iOS never refuses, on Wi-Fi or cellular.
///
/// `http://127.0.0.1:47690/ready` is the question to ask before Cellular Data goes off. It answers
/// `true` when there is nothing to do (the tunnel still answers, or Wi-Fi is there), and otherwise
/// `false` once the proxy's VPN has been steady for a few seconds: turned off any sooner after
/// Wi-Fi dropped, cellular took the VPN down with it and no connection could be made at all.
///
/// The shared shortcut, Nivo Loopback (the owner's, 2026-11-20), asks in that order: Set VPN, `/ready`,
/// and only on `false` Wi-Fi off, Cellular Data off, `/reconnect`, Cellular Data on, Wi-Fi on. So it
/// changes nothing while the connection is fine, and can be run at any time the loopback is off.
///
/// The shortcut file itself ships in the app bundle and Setup hands it over as a file (to Shortcuts,
/// Files or AirDrop): the shortcut the owner ends up with is this build's file, so its URLs and the
/// listener can never disagree.
@MainActor
final class HistoryReconnect: ObservableObject {
    static let shared = HistoryReconnect()

    static let port: UInt16 = 47690
    /// The shortcut in the app bundle, read once: it is the file this build hands over, so the
    /// shortcut on the iPhone can never ask an address this build does not listen on.
    static let shortcutFile: Data? = {
        guard let url = Bundle.main.url(forResource: "Nivo Loopback", withExtension: "shortcut") else {
            AppLog.shared.add("loopback", "reconnect: the shortcut file is missing from the bundle")
            return nil
        }
        return try? Data(contentsOf: url)
    }()
    /// That same file in Documents, where Shortcuts, Files and AirDrop can open it.
    /// The Shortcuts import URL takes iCloud links only — it answers “invalid URL” for this
    /// iPhone's own address — so the owner imports the file itself.
    static func shortcutFileURL() -> URL? {
        guard let bundled = Bundle.main.url(forResource: "Nivo Loopback", withExtension: "shortcut"),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            AppLog.shared.add("loopback", "reconnect: the shortcut file is missing from the bundle")
            return nil
        }
        let destination = documents.appendingPathComponent("Nivo Loopback.shortcut")
        let files = FileManager.default
        try? files.removeItem(at: destination)
        do {
            try files.copyItem(at: bundled, to: destination)
        } catch {
            AppLog.shared.add("loopback", "reconnect: cannot put the shortcut in Documents: \(error.localizedDescription)")
            return nil
        }
        return destination
    }
    /// Runs the shared shortcut by the name it arrives with, which is the file's name without
    /// `.shortcut`: Shortcuts names an imported file by its filename.
    static let run: URL = {
        var components = URLComponents(string: "shortcuts://run-shortcut")!
        components.queryItems = [URLQueryItem(name: "name", value: "Nivo Loopback")]
        return components.url!
    }()

    /// When a shortcut last asked, and whether a read came through.
    @Published private(set) var lastAt: Date? = UserDefaults.standard.object(forKey: "history.reconnect.at") as? Date
    @Published private(set) var lastWorked = UserDefaults.standard.bool(forKey: "history.reconnect.ok")

    /// The owner was shown the shortcut in Setup and opened it or its steps: the loopback step no
    /// longer waits on this page for it.
    @Published var asked = UserDefaults.standard.bool(forKey: "loopback.cellularAsked") {
        didSet { UserDefaults.standard.set(asked, forKey: "loopback.cellularAsked") }
    }

    /// The link of the shared shortcut the owner last opened from Nivo. The one before it had
    /// another name (Nivo Loopback Cellular) and did not ask `/ready`, so it is not run by name.
    @Published private(set) var opened = UserDefaults.standard.string(forKey: "loopback.shortcutLink") {
        didSet { UserDefaults.standard.set(opened, forKey: "loopback.shortcutLink") }
    }

    /// Whether the owner got the shortcut that can be run at any time: Run the Shortcut is offered.
    /// Whether Nivo has handed the shortcut to this owner, by the file's own name.
    var canRun: Bool { opened != nil }

    /// The signed shortcut for the owner to add: the file in Documents, noted as shown and as theirs.
    func take() -> URL? {
        asked = true
        guard let file = Self.shortcutFileURL() else { return nil }
        opened = file.lastPathComponent
        return file
    }

    /// The shortcut asked Nivo to reconnect at least once on this iPhone: it is set up. Screen
    /// History cannot be turned on before that (the owner, 2026-11-19: optional in Setup, needed
    /// for Screen History). A switch that is already on stays on.
    var isSetUp: Bool { lastAt != nil }

    /// The Screen History switch, which turns on only once the shortcut is set up.
    static func gated(_ enabled: Binding<Bool>, refused: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { enabled.wrappedValue },
            set: { on in
                if on, !shared.isSetUp {
                    refused.wrappedValue = true
                } else {
                    enabled.wrappedValue = on
                }
            }
        )
    }

    private var listener: NWListener?
    private nonisolated let queue = DispatchQueue(label: "com.francisliu.nivo.history.reconnect")

    /// A shortcut asked and got its answer. The collector's own line says what happened.
    func note(worked: Bool) {
        lastAt = Date()
        lastWorked = worked
        UserDefaults.standard.set(lastAt, forKey: "history.reconnect.at")
        UserDefaults.standard.set(worked, forKey: "history.reconnect.ok")
    }

    /// Listens while Nivo runs, and only on this iPhone's own address.
    func listen(_ on: Bool, model: AppModel) {
        guard on != (listener != nil) else { return }
        guard on else {
            listener?.cancel()
            listener = nil
            return
        }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let listener = try? NWListener(using: parameters) else {
            AppLog.shared.add("loopback", "reconnect: cannot listen on 127.0.0.1:\(Self.port)")
            return
        }
        let queue = queue
        listener.newConnectionHandler = { [weak model] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let first = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: "\r\n").first ?? ""
                let reconnects = first.hasPrefix("GET /reconnect") || first.hasPrefix("POST /reconnect")
                let readies = first.hasPrefix("GET /ready") || first.hasPrefix("POST /ready")
                let asks = reconnects || readies
                Task { @MainActor in
                    var body = "not found"
                    if asks, let model {
                        let collector = HistoryCollector.shared
                        let yes: Bool
                        if readies {
                            yes = await collector.ready(model, by: "a shortcut")
                        } else {
                            yes = await collector.reconnectSoon(model, by: "a shortcut")
                        }
                        body = yes ? "true" : "false"
                    }
                    let answer = "HTTP/1.1 \(asks ? "200 OK" : "404 Not Found")\r\nContent-Type: text/plain\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                Task { @MainActor [weak self] in
                    AppLog.shared.add("loopback", "reconnect: the listener failed: \(error.localizedDescription)")
                    self?.listener?.cancel()
                    self?.listener = nil
                }
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }
}
