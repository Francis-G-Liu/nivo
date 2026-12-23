import Contacts
import EventKit
import MediaPlayer
import XCTest
@testable import Nivo

/// The framework tools that replace tapping through Calendar, Reminders, Contacts, Health, Home,
/// Bluetooth and Apple Music: what the model is offered, how a call is read, and that a malformed
/// call is answered in words without asking the owner for anything.
@MainActor
final class NativeToolsTests: XCTestCase {
    private let expected: [String] = [
        "calendar", "reminders", "contacts", "health", "home", "bluetooth", "music",
    ]

    func testEveryNativeToolIsDeclaredOnceWithAnAction() {
        XCTAssertEqual(Set(expected), NativeTools.names)
        XCTAssertEqual(Set(expected), Set(NativeTools.specs.map(\.name)))
        XCTAssertEqual(expected.count, NativeTools.specs.count)
        for spec in NativeTools.specs {
            XCTAssertEqual(spec.schema["type"] as? String, "object", spec.name)
            XCTAssertEqual(spec.schema["additionalProperties"] as? Bool, false, spec.name)
            XCTAssertEqual(spec.schema["required"] as? [String], ["action"], spec.name)
            let properties = spec.schema["properties"] as? [String: Any]
            let action = properties?["action"] as? [String: Any]
            XCTAssertEqual(action?["type"] as? String, "string", spec.name)
            XCTAssertFalse((action?["enum"] as? [String] ?? []).isEmpty, spec.name)
            XCTAssertFalse(spec.description.isEmpty, spec.name)
        }
    }

    func testTheChatOffersTheNativeToolsAndSplitViewDoesNot() {
        let chat = Set(Harness.toolSpecs(inSplitView: false, includeScreenHistory: false).map(\.name))
        XCTAssertTrue(Set(expected).isSubset(of: chat))
        let split = Set(Harness.toolSpecs(inSplitView: true, includeScreenHistory: false).map(\.name))
        XCTAssertTrue(Set(expected).isDisjoint(with: split))
        XCTAssertTrue(Harness.instructions.contains(NativeTools.instructions))
    }

    func testTheInstructionsNameTheFrameworksAndTheSettingToChange() {
        for word in ["calendar", "reminders", "contacts", "health", "home", "bluetooth", "music"] {
            XCTAssertTrue(NativeTools.instructions.lowercased().contains(word), word)
        }
        XCTAssertTrue(NativeTools.instructions.contains("Settings › Apps › Nivo"))
        XCTAssertTrue(NativeTools.instructions.contains("ISO 8601"))
    }

    func testArgumentsReadOnlyTrimmedStringsAndRealNumbers() {
        let arguments = NativeArguments(#"{"action":" CREATE ","title":"  Standup  ","limit":12,"allDay":true,"amount":250}"#)
        XCTAssertEqual(arguments.action, "create")
        XCTAssertEqual(arguments.string("title"), "Standup")
        XCTAssertEqual(arguments.int("limit"), 12)
        XCTAssertEqual(arguments.bool("allDay"), true)
        XCTAssertNil(arguments.string("amount"), "a number is not a string argument")
        XCTAssertNil(arguments.string("missing"))
        XCTAssertNil(NativeArguments(#"{"action":"   "}"#).action)
        XCTAssertNil(NativeArguments("not json").action)
    }

    func testDatesReadISOWithAndWithoutAZoneAndTheOwnersOwnDay() {
        var beijing = Calendar(identifier: .gregorian)
        beijing.timeZone = TimeZone(secondsFromGMT: 8 * 3_600)!
        let zoned = NativeDate.parse("2026-12-13T09:00:00+08:00")
        XCTAssertEqual(zoned, beijing.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9)))

        let local = NativeDate.parse("2026-12-13 09:00")
        XCTAssertEqual(local, Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9)))

        let day = NativeDate.parse("2026-12-13")
        XCTAssertEqual(day, Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 13)))

        XCTAssertNil(NativeDate.parse("tomorrow"))
        XCTAssertNil(NativeDate.parse(""))

        let now = Date(timeIntervalSince1970: 1_797_000_000)
        XCTAssertEqual(NativeDate.parse(NativeDate.text(now))?.timeIntervalSince1970 ?? 0,
                       now.timeIntervalSince1970, accuracy: 1)
    }

    func testAMalformedCallIsAnsweredWithoutAskingTheOwner() async {
        let cases: [(String, String, String)] = [
            ("calendar", "{}", "calendar needs an action"),
            ("calendar", #"{"action":"shrug"}"#, "calendar has no action named shrug"),
            ("reminders", "{}", "reminders needs an action"),
            ("reminders", #"{"action":"shrug"}"#, "reminders has no action named shrug"),
            ("contacts", #"{"action":"shrug"}"#, "contacts has no action named shrug"),
            ("health", #"{"action":"shrug"}"#, "health has no action named shrug"),
            ("home", #"{"action":"shrug"}"#, "home has no action named shrug"),
            ("bluetooth", #"{"action":"shrug"}"#, "bluetooth has no action named shrug"),
            ("music", #"{"action":"shrug"}"#, "music has no action named shrug"),
            ("web_search", "{}", "There is no native tool named web_search"),
        ]
        for (tool, arguments, expected) in cases {
            let answer = await NativeTools.perform(tool, arguments: arguments)
            XCTAssertTrue(answer.isError, "\(tool) \(arguments)")
            XCTAssertTrue(answer.text.contains(expected), "\(tool) \(arguments): \(answer.text)")
            XCTAssertNil(answer.jpeg)
        }
    }

    func testTheFrameworkUsagesAreInTheBundle() {
        let keys = [
            "NSCalendarsFullAccessUsageDescription",
            "NSRemindersFullAccessUsageDescription",
            "NSContactsUsageDescription",
            "NSHealthShareUsageDescription",
            "NSHealthUpdateUsageDescription",
            "NSHomeKitUsageDescription",
            "NSBluetoothAlwaysUsageDescription",
            "NSAppleMusicUsageDescription",
        ]
        for key in keys {
            let value = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
            XCTAssertTrue(value.contains("Nivo"), key)
        }
    }

    func testEveryPermissionOnThePageHasANameASymbolAndItsOwnStatusWord() {
        XCTAssertEqual(NativePermission.allCases.count, expected.count)
        for permission in NativePermission.allCases {
            XCTAssertTrue(expected.contains(permission.rawValue), permission.rawValue)
            XCTAssertFalse(permission.symbol.isEmpty, permission.rawValue)
            XCTAssertEqual(AppLocalization.text(permission.title), permission.title.key, permission.rawValue)
        }
        // Two permissions that read the same on the page would be two rows the owner cannot tell apart.
        XCTAssertEqual(Set(NativePermission.allCases.map { AppLocalization.text($0.title) }).count, expected.count)
        XCTAssertEqual(Set(NativePermission.allCases.map(\.symbol)).count, expected.count)
    }

    func testThePermissionNamesAndStatusesReadInBothChineseScripts() {
        let saved = AppLocalization.shared.preference
        defer { AppLocalization.shared.preference = saved }

        AppLocalization.shared.preference = "zh-Hans"
        XCTAssertEqual(AppLocalization.text(NativePermission.calendar.title), "日历")
        XCTAssertEqual(AppLocalization.text(NativePermission.contacts.title), "通讯录")
        XCTAssertEqual(AppLocalization.text(NativePermission.health.title), "健康")
        XCTAssertEqual(AppLocalization.text(NativePermission.home.title), "家庭")
        XCTAssertEqual(AppLocalization.text(NativePermissionStatus.notAsked.label), "未请求")
        XCTAssertEqual(AppLocalization.text(NativePermissionStatus.allowed.label), "已允许")

        AppLocalization.shared.preference = "zh-Hant"
        XCTAssertEqual(AppLocalization.text(NativePermission.calendar.title), "行事曆")
        XCTAssertEqual(AppLocalization.text(NativePermission.reminders.title), "提醒事項")
        XCTAssertEqual(AppLocalization.text(NativePermission.contacts.title), "聯絡人")
        XCTAssertEqual(AppLocalization.text(NativePermissionStatus.denied.label), "已拒絕")
        XCTAssertEqual(AppLocalization.text(NativePermissionStatus.unavailable.label), "不可用")
    }

    func testTheConnectorsRowCountsTheAllowedPermissions() {
        let parts = NativePermissionsView.allowedSummary.split(separator: "/")
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(Int(parts[1]), NativePermission.allCases.count)
        XCTAssertEqual(Int(parts[0]), NativePermission.allCases.filter { $0.status.isAllowed }.count)
        assertOnlyAllowedCountsAsAllowed()
    }

    /// iOS has no public way to read this app's own entitlements; HealthKit's error is the evidence
    /// that a signing cannot carry Health, and that is what the page and the tool act on.
    func testAnEntitlementErrorIsReadAsAMissingCapability() {
        let missing = NSError(domain: "com.apple.healthkit", code: 0,
                              userInfo: [NSLocalizedDescriptionKey: "Missing com.apple.developer.healthkit entitlement."])
        XCTAssertTrue(nativeMissingCapability(missing))
        XCTAssertFalse(nativeMissingCapability(NSError(domain: NSURLErrorDomain, code: -1009,
                                                       userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."])))
    }

    /// Health and Home are never claimed as allowed: iOS does not report reads there, and a signature
    /// without the capability can never be given the permission at all. The page said "asked" for
    /// both, so a tap looked like it had worked when iOS had not even shown a sheet.
    func testHealthAndHomeNeverSayAllowed() {
        XCTAssertNotEqual(NativePermission.health.status, .allowed)
        XCTAssertNotEqual(NativePermission.home.status, .allowed)
        if NativePermissionMemory.wasToldMissingCapability(.health) {
            XCTAssertEqual(NativePermission.health.status, .unavailable)
        }
    }

    private func assertOnlyAllowedCountsAsAllowed() {
        for status in [NativePermissionStatus.notAsked, .asked, .denied, .unavailable] {
            XCTAssertFalse(status.isAllowed)
        }
        XCTAssertTrue(NativePermissionStatus.allowed.isAllowed)
    }
}

/// The shortcut's file: the only health source a free-Apple-ID signature can have. Its format is
/// written by hand in Shortcuts, so the reader has to be forgiving — one bad line must not cost the
/// others — and the answer must say how old the file is, or a stale number reads as today's.
@MainActor
final class HealthFileTests: XCTestCase {
    private var file: URL? { HealthFile.url }
    private static let missingKey = "nativePermissionMissingCapability.health"

    /// These tests stand in for the build a free Apple ID signs, whose Health request iOS refuses
    /// for want of the entitlement; that refusal is what turns `health` toward the file.
    override func setUp() {
        super.setUp()
        UserDefaults.standard.set(true, forKey: Self.missingKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: Self.missingKey)
        if let file { try? FileManager.default.removeItem(at: file) }
        super.tearDown()
    }

    func testEachLineIsAMetricAValueAndADate() {
        let readings = HealthFile.readings(in: """
            steps 8123 2026-12-13
            water 1500 2026-12-13
            sleep 25200 2026-12-13
            heartRate 72 2026-12-13T08:00:00+08:00
            weight 68,4 2026-12-13T07:30:00+08:00
            """)
        XCTAssertEqual(readings.map(\.metric), [.steps, .water, .sleep, .heartRate, .weight])
        XCTAssertEqual(readings[0].value, 8123)
        XCTAssertEqual(readings[4].value, 68.4, "A decimal comma is what a Chinese phone writes")
        XCTAssertNotNil(readings[0].at)
    }

    func testAHeaderOrAnUnknownNameCostsItsOwnLineOnly() {
        let readings = HealthFile.readings(in: """
            # written by Nivo Health
            steps 8123 2026-12-13
            mood wonderful 2026-12-13
            water fast 2026-12-13
            water 1500 2026-12-13
            """)
        XCTAssertEqual(readings.count, 2)
        XCTAssertEqual(readings.map(\.metric), [.steps, .water])
    }

    func testTheAnswerNamesEachNumberAndWhereItCameFrom() throws {
        let today = "2026-12-13"
        let now = try XCTUnwrap(NativeDate.parse("2026-12-13T12:00:00+08:00"))
        let snapshot = HealthFile.Snapshot(readings: HealthFile.readings(in: """
            steps 8123 \(today)
            water 1500 \(today)
            sleep 25200 \(today)
            heartRate 72 2026-12-13T11:00:00+08:00
            weight 68.4 2026-12-13T07:30:00+08:00
            """), writtenAt: now.addingTimeInterval(-60))
        let text = HealthFileAnswer.summary(snapshot, now: now)
        XCTAssertTrue(text.contains("shortcut"), text)
        XCTAssertTrue(text.contains("Steps today: 8123"), text)
        XCTAssertTrue(text.contains("Water today: 1500 ml"), text)
        XCTAssertTrue(text.contains("7 h 0 min"), text)
        XCTAssertTrue(text.contains("72 bpm"), text)
        XCTAssertTrue(text.contains("68.4 kg"), text)
        XCTAssertTrue(text.contains("1 min ago"), text)
    }

    func testAnOldFileSaysSoInsteadOfPassingForToday() throws {
        let now = Date()
        let snapshot = HealthFile.Snapshot(readings: [HealthFile.Reading(metric: .steps, value: 100, at: now)],
                                           writtenAt: now.addingTimeInterval(-3 * 86_400))
        let text = HealthFileAnswer.freshness(snapshot, now: now)
        XCTAssertTrue(text.contains("3 days ago"), text)
        XCTAssertTrue(text.contains("automation"), text)
    }

    func testHealthAnswersFromTheFileWhenHealthKitIsOutOfReach() async throws {
        let now = Date()
        let day = NativeDate.text(now).prefix(10)
        let file = try XCTUnwrap(self.file, "the app's Documents folder")
        try """
            steps 4321 \(day)
            heartRate 66 \(NativeDate.text(now))
            """.write(to: file, atomically: true, encoding: .utf8)

        let answer = await NativeTools.perform("health", arguments: #"{"action":"summary"}"#)
        XCTAssertFalse(answer.isError, answer.text)
        XCTAssertTrue(answer.text.contains("Steps today: 4321"), answer.text)
        XCTAssertTrue(answer.text.contains("66 bpm"), answer.text)

        let logged = await NativeTools.perform("health", arguments: #"{"action":"log","metric":"water","amount":250}"#)
        XCTAssertTrue(logged.isError, logged.text)
        XCTAssertTrue(logged.text.contains("cannot write"), logged.text)
    }

    func testWithoutTheFileHealthSaysHowToMakeOne() async {
        try? FileManager.default.removeItem(at: HealthFile.url!)
        let answer = await NativeTools.perform("health", arguments: #"{"action":"summary"}"#)
        XCTAssertTrue(answer.isError, answer.text)
        XCTAssertTrue(answer.text.contains("health.txt"), answer.text)
        XCTAssertTrue(answer.text.contains("System Permissions"), answer.text)
    }
}

/// The writes themselves, against this iPhone's or this simulator's own stores: an event, a
/// reminder and a contact go in through the framework, are read back with the id the tool answered,
/// and come out again. Skipped unless the permission is already granted, so a run never posts a
/// system prompt of its own; grant it first with
/// `xcrun simctl privacy <device> grant calendar com.francisliu.nivo` (and reminders, contacts).
@MainActor
final class NativeFrameworksLiveTests: XCTestCase {
    func testAnEventGoesInComesBackAndIsDeleted() async throws {
        try XCTSkipUnless(EKEventStore.authorizationStatus(for: .event) == .fullAccess,
                          "Calendar access is not granted on this device")
        try XCTSkipIf(NativeEventStore.shared.calendars(for: .event).isEmpty,
                      "This device has no event calendar")
        let title = "Nivo native tool test \(UUID().uuidString.prefix(8))"
        let start = Date().addingTimeInterval(7_200)
        let created = await NativeTools.perform("calendar", arguments: Self.json([
            "action": "create",
            "title": title,
            "start": NativeDate.text(start),
            "end": NativeDate.text(start.addingTimeInterval(3_600)),
            "notes": "Written by NativeToolsTests.",
        ]))
        XCTAssertFalse(created.isError, created.text)
        XCTAssertTrue(created.text.contains(title), created.text)
        let id = try XCTUnwrap(Self.identifier(in: created.text), created.text)

        let listed = await NativeTools.perform("calendar", arguments: Self.json([
            "action": "events",
            "from": NativeDate.text(start.addingTimeInterval(-600)),
            "to": NativeDate.text(start.addingTimeInterval(600)),
        ]))
        XCTAssertFalse(listed.isError, listed.text)
        XCTAssertTrue(listed.text.contains(title), listed.text)
        XCTAssertTrue(listed.text.contains(id), listed.text)

        let deleted = await NativeTools.perform("calendar", arguments: Self.json([
            "action": "delete",
            "id": id,
        ]))
        XCTAssertFalse(deleted.isError, deleted.text)

        let after = await NativeTools.perform("calendar", arguments: Self.json([
            "action": "events",
            "from": NativeDate.text(start.addingTimeInterval(-600)),
            "to": NativeDate.text(start.addingTimeInterval(600)),
        ]))
        XCTAssertFalse(after.text.contains(title), after.text)
    }

    func testAReminderGoesInIsCompletedAndDeleted() async throws {
        try XCTSkipUnless(EKEventStore.authorizationStatus(for: .reminder) == .fullAccess,
                          "Reminders access is not granted on this device")
        try XCTSkipIf(NativeEventStore.shared.calendars(for: .reminder).isEmpty,
                      "This device has no reminder list")
        let title = "Nivo native tool test \(UUID().uuidString.prefix(8))"
        let created = await NativeTools.perform("reminders", arguments: Self.json([
            "action": "create",
            "title": title,
            "due": NativeDate.text(Date().addingTimeInterval(3_600)),
            "notes": "Written by NativeToolsTests.",
        ]))
        XCTAssertFalse(created.isError, created.text)
        let id = try XCTUnwrap(Self.identifier(in: created.text), created.text)

        let listed = await NativeTools.perform("reminders", arguments: Self.json([
            "action": "items",
            "limit": 100,
        ]))
        XCTAssertTrue(listed.text.contains(title), listed.text)

        let completed = await NativeTools.perform("reminders", arguments: Self.json([
            "action": "complete",
            "id": id,
        ]))
        XCTAssertFalse(completed.isError, completed.text)
        XCTAssertTrue(completed.text.contains("completed"), completed.text)

        let deleted = await NativeTools.perform("reminders", arguments: Self.json([
            "action": "delete",
            "id": id,
        ]))
        XCTAssertFalse(deleted.isError, deleted.text)
    }

    func testAContactGoesInAndIsFoundByName() async throws {
        try XCTSkipUnless(CNContactStore.authorizationStatus(for: .contacts) == .authorized
                            || CNContactStore.authorizationStatus(for: .contacts) == .limited,
                          "Contacts access is not granted on this device")
        let name = "Nivotest" + UUID().uuidString.prefix(6)
        let created = await NativeTools.perform("contacts", arguments: Self.json([
            "action": "create",
            "givenName": name,
            "phone": "+15550100",
        ]))
        XCTAssertFalse(created.isError, created.text)

        let found = await NativeTools.perform("contacts", arguments: Self.json([
            "action": "search",
            "query": name,
        ]))
        XCTAssertFalse(found.isError, found.text)
        XCTAssertTrue(found.text.contains(name), found.text)
        Self.removeTestContacts(matching: "Nivotest")
    }

    /// The tool has no delete on purpose; the test cleans its own people out of Contacts so a
    /// second run does not pile them up.
    private static func removeTestContacts(matching prefix: String) {
        let request = CNContactFetchRequest(keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor, CNContactGivenNameKey as CNKeyDescriptor])
        let store = CNContactStore()
        let save = CNSaveRequest()
        try? store.enumerateContacts(with: request) { contact, _ in
            guard contact.givenName.hasPrefix(prefix),
                  let mutable = contact.mutableCopy() as? CNMutableContact else { return }
            save.delete(mutable)
        }
        try? store.execute(save)
    }

    private static func json(_ values: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: values)
        return String(decoding: data, as: UTF8.self)
    }

    func testBluetoothAnswersItsStateRatherThanWaitingForever() async {
        let answer = await NativeTools.perform("bluetooth", arguments: #"{"action":"state"}"#)
        XCTAssertFalse(answer.text.isEmpty)
        #if targetEnvironment(simulator)
        XCTAssertTrue(answer.isError, answer.text)
        XCTAssertTrue(answer.text.contains("does not support Bluetooth"), answer.text)
        #endif
    }

    func testALibrarySearchIsAnsweredWhenThereIsNothingToFind() async throws {
        try XCTSkipUnless(MPMediaLibrary.authorizationStatus() == .authorized,
                          "Apple Music access is not granted on this device")
        let answer = await NativeTools.perform("music", arguments: #"{"action":"search","query":"Nivotestzzz"}"#)
        XCTAssertFalse(answer.isError, answer.text)
        XCTAssertTrue(answer.text.contains("No song in the owner's library matches"), answer.text)
    }

    /// The id at the end of a tool's answer line: "… · id XXXXX".
    private static func identifier(in text: String) -> String? {
        for line in text.split(separator: "\n") {
            guard let range = line.range(of: " · id ") else { continue }
            let id = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !id.isEmpty { return id }
        }
        return nil
    }
}
