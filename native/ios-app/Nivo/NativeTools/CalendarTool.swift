import EventKit
import Foundation
import NivoCore

/// The owner's Calendar through EventKit, so an event is added, moved or removed as data instead of
/// by opening Calendar and tapping its screens. The system permission is asked on the first call.
@MainActor
enum CalendarTool {
    static let name = "calendar"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's own Calendar, through the system Calendar permission. action calendars lists every event calendar with its source and whether it is the default; events lists what is on between from and to (both ISO 8601, default today to a week from today), with each event's id, times, title, calendar and location; create adds one event (title, start, end, allDay, location, notes, calendar); update changes the event with the id an earlier answer gave (any of title, start, end, allDay, location, notes, calendar); delete removes that event. Use this instead of tapping through Calendar. A new event needs the owner's words for its title and time; put what they are asking for in notes.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["calendars", "events", "create", "update", "delete"]],
            "id": ["type": "string", "description": "The event id an earlier answer gave."],
            "title": nativeString,
            "start": ["type": "string", "description": "ISO 8601 with the owner's time zone, e.g. 2026-12-13T09:00:00+08:00."],
            "end": ["type": "string", "description": "ISO 8601 with the owner's time zone; one hour after start, or a whole day when allDay, unless given."],
            "allDay": ["type": "boolean"],
            "location": nativeString,
            "notes": nativeString,
            "calendar": ["type": "string", "description": "A calendar title from calendars; the default calendar unless given."],
            "from": ["type": "string", "description": "ISO 8601; the start of today unless given."],
            "to": ["type": "string", "description": "ISO 8601; seven days after from unless given."],
            "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "How many events to answer, 50 unless the owner asks for another number."],
        ], ["action"]))

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("calendar needs an action: calendars, events, create, update or delete.")
        }
        switch action {
        case "calendars", "events", "create", "update", "delete": break
        default:
            return nativeFailure("calendar has no action named \(action). Use calendars, events, create, update or delete.")
        }
        if let refusal = await NativeEventAccess.allowed(.event) { return refusal }
        switch action {
        case "calendars": return calendars()
        case "events": return events(arguments)
        case "create": return create(arguments)
        case "update": return update(arguments)
        default: return delete(arguments)
        }
    }

    private static func calendars() -> NivoCore.ToolAnswer {
        let all = NativeEventStore.shared.calendars(for: .event)
        guard !all.isEmpty else {
            return nativeAnswer("There are no event calendars on this iPhone.")
        }
        let defaultID = NativeEventStore.shared.defaultCalendarForNewEvents?.calendarIdentifier
        let lines = all.map { calendar -> String in
            var parts = [calendar.title, calendar.source.title]
            if calendar.calendarIdentifier == defaultID { parts.append("default") }
            if !calendar.allowsContentModifications { parts.append("read-only") }
            return "- " + parts.joined(separator: " · ")
        }
        return nativeAnswer("Calendars:\n" + lines.joined(separator: "\n"))
    }

    private static func events(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        let from: Date
        if let text = arguments.string("from") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("from is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T00:00:00+08:00.")
            }
            from = date
        } else {
            from = NativeDate.startOfToday()
        }
        let to: Date
        if let text = arguments.string("to") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("to is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T00:00:00+08:00.")
            }
            to = date
        } else {
            to = from.addingTimeInterval(7 * 86_400)
        }
        guard to > from else {
            return nativeFailure("to is not after from, so the range is empty.")
        }
        var filter: [EKCalendar]?
        if let title = arguments.string("calendar") {
            guard let calendar = matching(title) else {
                return nativeFailure("There is no event calendar titled \(title). Call calendars to see the titles.")
            }
            filter = [calendar]
        }
        let predicate = NativeEventStore.shared.predicateForEvents(withStart: from, end: to, calendars: filter)
        let found = NativeEventStore.shared.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        let limit = min(max(arguments.int("limit") ?? 50, 1), 100)
        guard !found.isEmpty else {
            return nativeAnswer("No events between \(NativeDate.text(from)) and \(NativeDate.text(to))\(filter?.first.map { " in \($0.title)" } ?? "").")
        }
        var lines = ["Events between \(NativeDate.text(from)) and \(NativeDate.text(to)) (\(found.count)):"]
        lines.append(contentsOf: found.prefix(limit).map(line))
        if found.count > limit { lines.append("… and \(found.count - limit) more; narrow from and to or raise limit.") }
        return nativeAnswer(lines.joined(separator: "\n"))
    }

    private static func create(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let title = arguments.string("title") else {
            return nativeFailure("A new event needs a title: what the owner calls it.")
        }
        guard let startText = arguments.string("start"), let start = NativeDate.parse(startText) else {
            return nativeFailure("A new event needs start, an ISO 8601 date and time with the owner's zone, such as 2026-12-13T09:00:00+08:00.")
        }
        let allDay = arguments.bool("allDay") ?? false
        var end: Date
        if let text = arguments.string("end") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("end is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T10:00:00+08:00.")
            }
            end = date
        } else {
            end = start.addingTimeInterval(allDay ? 86_400 : 3_600)
        }
        if end <= start { end = start.addingTimeInterval(allDay ? 86_400 : 3_600) }
        let calendar: EKCalendar
        switch calendarForNewEvent(named: arguments.string("calendar")) {
        case .value(let value): calendar = value
        case .refusal(let answer): return answer
        }
        let event = EKEvent(eventStore: NativeEventStore.shared)
        event.calendar = calendar
        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        event.location = arguments.string("location")
        event.notes = arguments.string("notes")
        do {
            try NativeEventStore.shared.save(event, span: .thisEvent, commit: true)
        } catch {
            return nativeFailure("Calendar could not save the event: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "calendar create")
        return nativeAnswer("Created:\n" + line(event))
    }

    private static func update(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let id = arguments.string("id") else {
            return nativeFailure("update needs the id of the event, as an earlier answer gave it.")
        }
        guard let event = NativeEventStore.shared.event(withIdentifier: id) else {
            return nativeFailure("There is no event with id \(id). Call events for the current ids.")
        }
        if let title = arguments.string("title") { event.title = title }
        if let allDay = arguments.bool("allDay") { event.isAllDay = allDay }
        if let text = arguments.string("start") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("start is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T09:00:00+08:00.")
            }
            event.startDate = date
        }
        if let text = arguments.string("end") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("end is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T10:00:00+08:00.")
            }
            event.endDate = date
        }
        if let location = arguments.string("location") { event.location = location }
        if let notes = arguments.string("notes") { event.notes = notes }
        if let name = arguments.string("calendar") {
            switch calendarForNewEvent(named: name) {
            case .value(let calendar): event.calendar = calendar
            case .refusal(let answer): return answer
            }
        }
        if event.endDate <= event.startDate {
            event.endDate = event.startDate.addingTimeInterval(event.isAllDay ? 86_400 : 3_600)
        }
        do {
            try NativeEventStore.shared.save(event, span: .thisEvent, commit: true)
        } catch {
            return nativeFailure("Calendar could not save the change: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "calendar update")
        return nativeAnswer("Updated:\n" + line(event))
    }

    private static func delete(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let id = arguments.string("id") else {
            return nativeFailure("delete needs the id of the event, as an earlier answer gave it.")
        }
        guard let event = NativeEventStore.shared.event(withIdentifier: id) else {
            return nativeFailure("There is no event with id \(id). Call events for the current ids.")
        }
        let summary = line(event)
        do {
            try NativeEventStore.shared.remove(event, span: .thisEvent, commit: true)
        } catch {
            return nativeFailure("Calendar could not remove the event: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "calendar delete")
        return nativeAnswer("Deleted:\n" + summary)
    }

    private static func matching(_ title: String) -> EKCalendar? {
        NativeEventStore.shared.calendars(for: .event).first {
            $0.title.compare(title, options: .caseInsensitive) == .orderedSame
        }
    }

    /// A calendar the owner may add to: the named one, else the default, else the first that is not
    /// read-only. A named calendar that cannot be written is refused rather than swapped silently.
    private static func calendarForNewEvent(named title: String?) -> NativePick<EKCalendar> {
        let all = NativeEventStore.shared.calendars(for: .event)
        if let title {
            guard let calendar = matching(title) else {
                return .refusal(nativeFailure("There is no event calendar titled \(title). Call calendars to see the titles."))
            }
            guard calendar.allowsContentModifications else {
                return .refusal(nativeFailure("\(title) is read-only, so no event can be added to it. Pick another calendar from calendars."))
            }
            return .value(calendar)
        }
        if let calendar = NativeEventStore.shared.defaultCalendarForNewEvents, calendar.allowsContentModifications {
            return .value(calendar)
        }
        guard let calendar = all.first(where: { $0.allowsContentModifications }) else {
            return .refusal(nativeFailure("No calendar on this iPhone allows new events."))
        }
        return .value(calendar)
    }

    private static func line(_ event: EKEvent) -> String {
        var parts = [
            "\(NativeDate.text(event.startDate)) – \(NativeDate.text(event.endDate))",
            event.title ?? "(untitled)",
            event.calendar.title,
        ]
        if event.isAllDay { parts.append("all day") }
        if let location = event.location, !location.isEmpty { parts.append(location) }
        parts.append("id \(event.eventIdentifier ?? "unknown")")
        return "- " + parts.joined(separator: " · ")
    }
}
