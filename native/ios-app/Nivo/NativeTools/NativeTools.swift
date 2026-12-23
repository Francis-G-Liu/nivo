import EventKit
import Foundation
import NivoCore

/// The owner's own data through the framework that holds it, in place of tapping through the app:
/// Calendar and Reminders (EventKit), Contacts, Health, Home, Bluetooth and Apple Music.
///
/// Each tool asks for its system permission on the first call and answers where to change it when
/// the owner refuses. A refusal stays a refusal: these tools never fall back to the screen tools,
/// because a workflow the owner did not allow is not a workflow to work around.
enum NativeTools {
    static let names: Set<String> = [
        CalendarTool.name, RemindersTool.name, ContactsTool.name,
        HealthTool.name, HomeTool.name, BluetoothTool.name, MusicTool.name,
    ]

    static let specs: [ToolSpec] = [
        CalendarTool.spec, RemindersTool.spec, ContactsTool.spec,
        HealthTool.spec, HomeTool.spec, BluetoothTool.spec, MusicTool.spec,
    ]

    static let instructions = """
    The owner's calendar, reminders, contacts, health data, home accessories, Bluetooth and music answer through the system frameworks, which ask for their permission the first time. Prefer these tools over opening the app and tapping when the task adds, changes or reads an entry there: an event, a reminder, a contact, a drink or a weight in Health, a light or a scene at home, a Bluetooth device near the phone, or a song. Write only what the owner asked for, one entry per request, and send times as ISO 8601 with the owner's time zone (2026-12-13T09:00:00+08:00). When a tool answers that its permission is off, say which permission it is and that the owner can allow it in Settings › Apps › Nivo; do not try the same step by tapping the app unless the owner asks. When a tool answers that the data is not available on this iPhone, say that once and stop.
    """

    /// Runs one call of a native tool. The tool reads its own arguments, so a malformed call is
    /// answered in words rather than thrown.
    @MainActor static func perform(_ name: String, arguments raw: String) async -> NivoCore.ToolAnswer {
        let arguments = NativeArguments(raw)
        switch name {
        case CalendarTool.name: return await CalendarTool.perform(arguments)
        case RemindersTool.name: return await RemindersTool.perform(arguments)
        case ContactsTool.name: return await ContactsTool.perform(arguments)
        case HealthTool.name: return await HealthTool.perform(arguments)
        case HomeTool.name: return await HomeTool.perform(arguments)
        case BluetoothTool.name: return await BluetoothTool.perform(arguments)
        case MusicTool.name: return await MusicTool.perform(arguments)
        default: return nativeFailure("There is no native tool named \(name).")
        }
    }
}

/// One EventKit store for both Calendar and Reminders, created when the first of them runs so the
/// app does not touch the owner's calendars before a task needs them.
@MainActor enum NativeEventStore {
    static let shared = EKEventStore()
}

/// Asks once for Calendar or Reminders, then reports what the answer was.
@MainActor enum NativeEventAccess {
    /// nil when the owner has already allowed full access to `kind`.
    static func allowed(_ kind: EKEntityType) async -> NivoCore.ToolAnswer? {
        switch EKEventStore.authorizationStatus(for: kind) {
        case .fullAccess:
            return nil
        case .notDetermined:
            do {
                let granted = kind == .event
                    ? try await NativeEventStore.shared.requestFullAccessToEvents()
                    : try await NativeEventStore.shared.requestFullAccessToReminders()
                return granted ? nil : refusal(kind)
            } catch {
                return nativeFailure("Nivo could not ask for \(label(kind)) access: \(error.localizedDescription)")
            }
        case .denied, .restricted, .writeOnly:
            return refusal(kind)
        @unknown default:
            return refusal(kind)
        }
    }

    private static func label(_ kind: EKEntityType) -> String {
        kind == .event ? "Calendar" : "Reminders"
    }

    private static func refusal(_ kind: EKEntityType) -> NivoCore.ToolAnswer {
        let setting = kind == .event ? "Calendars" : "Reminders"
        return nativeFailure("\(label(kind)) access is off for Nivo. The owner can allow it in Settings › Apps › Nivo › \(setting), then ask again.")
    }
}

/// A lookup that either finds its value or answers why it could not, in the words the model reads.
enum NativePick<Value> {
    case value(Value)
    case refusal(NivoCore.ToolAnswer)
}

/// A call's arguments, read without trusting their types: an absent, empty or non-string value is
/// nil, so each tool can answer what it needed instead of trapping.
struct NativeArguments {
    private let values: [String: Any]

    init(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            values = [:]
            return
        }
        values = object
    }

    var action: String? { string("action")?.lowercased() }

    func string(_ key: String) -> String? {
        guard let value = values[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func int(_ key: String) -> Int? { (values[key] as? NSNumber)?.intValue }
    func double(_ key: String) -> Double? { (values[key] as? NSNumber)?.doubleValue }
    func bool(_ key: String) -> Bool? { values[key] as? Bool }
}

func nativeAnswer(_ text: String) -> NivoCore.ToolAnswer {
    NivoCore.ToolAnswer(text: text, jpeg: nil, isError: false)
}

func nativeFailure(_ text: String) -> NivoCore.ToolAnswer {
    NivoCore.ToolAnswer(text: text, jpeg: nil, isError: true)
}

/// Health is the one framework that says out loud when the signing cannot carry it. iOS has no public
/// way to read this app's own entitlements, so the request's error is the evidence: a build signed
/// without `com.apple.developer.healthkit` is answered with an error naming that entitlement, and no
/// sheet is ever shown. Reading that answer is what turns silence into a sentence.
func nativeMissingCapability(_ error: Error) -> Bool {
    error.localizedDescription.lowercased().contains("entitlement")
}

/// A JSON object schema for one native tool.
func nativeObject(_ properties: [String: Any], _ required: [String]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
}

let nativeString: [String: Any] = ["type": "string"]

/// ISO 8601 in and out. A time the model leaves without a zone is read in the owner's own zone, the
/// same one the answers are written in, so an event the owner asked for at nine does not move.
enum NativeDate {
    private static var iso: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone.current
        return formatter
    }

    private static var isoWithSeconds: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone.current
        return formatter
    }

    private static let localFormats = [
        "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd'T'HH:mm",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy-MM-dd",
    ]

    private static func local(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.isLenient = false
        formatter.dateFormat = format
        return formatter
    }

    /// nil when the text is not a date this tool understands.
    static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let date = isoWithSeconds.date(from: text) { return date }
        if let date = iso.date(from: text) { return date }
        for format in localFormats {
            if let date = local(format).date(from: text) { return date }
        }
        return nil
    }

    static func text(_ date: Date) -> String { iso.string(from: date) }

    static func startOfToday(_ now: Date = Date()) -> Date {
        Calendar.current.startOfDay(for: now)
    }

    /// "7 h 12 min", for a duration of sleep.
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        let hours = minutes / 60
        let rest = minutes % 60
        return hours > 0 ? "\(hours) h \(rest) min" : "\(rest) min"
    }
}
