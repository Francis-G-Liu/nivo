import XCTest
@testable import Nivo

/// The shortcut Nivo Loopback arrives from the app itself: the signed file ships in the bundle and
/// Nivo hands it to Shortcuts as a file. `shortcuts://import-shortcut` was tried first and answers
/// "invalid URL" for anything but an iCloud link, which is why the shortcut on the owner's iPhone
/// pointed at a port the app no longer listened on.
@MainActor
final class LoopbackShortcutFileTests: XCTestCase {
    func testTheSignedShortcutShipsInTheApp() {
        let file = HistoryReconnect.shortcutFile
        XCTAssertNotNil(
            file,
            "the app bundle must carry scripts/fixtures/Nivo Loopback.shortcut"
        )
        guard let file else { return }
        XCTAssertGreaterThan(file.count, 1_000)
        XCTAssertEqual(
            String(decoding: file.prefix(4), as: UTF8.self), "AEA1",
            "the bundled shortcut must keep its Apple signature, or Shortcuts refuses it"
        )
    }

    func testTheShortcutTheOwnerOpensIsThatSameFile() {
        guard let url = HistoryReconnect.shortcutFileURL() else {
            return XCTFail("the shortcut must reach Documents, where Files and Shortcuts open it")
        }
        XCTAssertEqual(url.lastPathComponent, "Nivo Loopback.shortcut")
        XCTAssertEqual(url.deletingLastPathComponent(), FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let written = try? Data(contentsOf: url)
        XCTAssertEqual(written, HistoryReconnect.shortcutFile)
    }

    func testTheListenerAnswersOnThePortTheShortcutAsks() {
        XCTAssertEqual(HistoryReconnect.port, 47690)
    }

    func testRunningTheShortcutFindsTheNameItWasImportedWith() {
        let url = HistoryReconnect.run
        XCTAssertEqual(url.scheme, "shortcuts")
        XCTAssertEqual(url.host, "run-shortcut")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "name" }?.value, "Nivo Loopback")
    }
}
