import EventKit
import Foundation
import NivoCore

/// The owner's Reminders through EventKit, so a reminder or a memo with a due date is added, finished
/// or removed as data instead of by opening Reminders and tapping its screens.
@MainActor
enum RemindersTool {
    static let name = "reminders"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's own Reminders, through the system Reminders permission. action lists lists every reminder list with its source and whether it is the default; items lists reminders (list by title, completed, from and to as ISO 8601 due-date range, limit); create adds one reminder (title, due, notes, list, priority); complete marks the reminder with the id an earlier answer gave as done; delete removes it. Use this instead of tapping through Reminders. A new reminder needs the owner's words for its title; due is theirs too, so leave it out when they gave no time.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["lists", "items", "create", "complete", "delete"]],
            "id": ["type": "string", "description": "The reminder id an earlier answer gave."],
            "title": nativeString,
            "due": ["type": "string", "description": "ISO 8601 with the owner's time zone, e.g. 2026-12-13T09:00:00+08:00; 2026-12-13 for a whole day."],
            "notes": nativeString,
            "list": ["type": "string", "description": "A list title from lists; the default list unless given."],
            "priority": ["type": "string", "enum": ["none", "low", "medium", "high"]],
            "completed": ["type": "boolean", "description": "items: true lists finished reminders, false or absent unfinished ones."],
            "from": ["type": "string", "description": "items: ISO 8601; no lower bound unless given."],
            "to": ["type": "string", "description": "items: ISO 8601; no upper bound unless given."],
            "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "How many reminders to answer, 25 unless the owner asks for another number."],
        ], ["action"]))

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("reminders needs an action: lists, items, create, complete or delete.")
        }
        switch action {
        case "lists", "items", "create", "complete", "delete": break
        default:
            return nativeFailure("reminders has no action named \(action). Use lists, items, create, complete or delete.")
        }
        if let refusal = await NativeEventAccess.allowed(.reminder) { return refusal }
        switch action {
        case "lists": return lists()
        case "items": return await items(arguments)
        case "create": return create(arguments)
        case "complete": return complete(arguments)
        default: return delete(arguments)
        }
    }

    private static func lists() -> NivoCore.ToolAnswer {
        let all = NativeEventStore.shared.calendars(for: .reminder)
        guard !all.isEmpty else {
            return nativeAnswer("There are no reminder lists on this iPhone.")
        }
        let defaultID = NativeEventStore.shared.defaultCalendarForNewReminders()?.calendarIdentifier
        let lines = all.map { list -> String in
            var parts = [list.title, list.source.title]
            if list.calendarIdentifier == defaultID { parts.append("default") }
            return "- " + parts.joined(separator: " · ")
        }
        return nativeAnswer("Reminder lists:\n" + lines.joined(separator: "\n"))
    }

    private static func items(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        var filter: [EKCalendar]?
        if let title = arguments.string("list") {
            guard let list = matching(title) else {
                return nativeFailure("There is no reminder list titled \(title). Call lists to see the titles.")
            }
            filter = [list]
        }
        let from: Date?
        if let text = arguments.string("from") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("from is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T00:00:00+08:00.")
            }
            from = date
        } else {
            from = nil
        }
        let to: Date?
        if let text = arguments.string("to") {
            guard let date = NativeDate.parse(text) else {
                return nativeFailure("to is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T00:00:00+08:00.")
            }
            to = date
        } else {
            to = nil
        }
        let completed = arguments.bool("completed") ?? false
        let predicate: NSPredicate
        if completed {
            predicate = NativeEventStore.shared.predicateForCompletedReminders(
                withCompletionDateStarting: from, ending: to, calendars: filter)
        } else {
            predicate = NativeEventStore.shared.predicateForIncompleteReminders(
                withDueDateStarting: from, ending: to, calendars: filter)
        }
        let found = await fetch(predicate)
        let limit = min(max(arguments.int("limit") ?? 25, 1), 100)
        guard !found.isEmpty else {
            return nativeAnswer("No \(completed ? "completed" : "unfinished") reminders\(filter?.first.map { " in \($0.title)" } ?? "").")
        }
        let sorted = found.sorted { left, right in
            switch (dueDate(left), dueDate(right)) {
            case let (l?, r?): return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return (left.title ?? "") < (right.title ?? "")
            }
        }
        var lines = ["Reminders (\(sorted.count)):"]
        lines.append(contentsOf: sorted.prefix(limit).map(line))
        if sorted.count > limit { lines.append("… and \(sorted.count - limit) more; narrow the list or raise limit.") }
        return nativeAnswer(lines.joined(separator: "\n"))
    }

    private static func create(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let title = arguments.string("title") else {
            return nativeFailure("A new reminder needs a title: what the owner wants to remember.")
        }
        let list: EKCalendar
        switch listForNewReminder(named: arguments.string("list")) {
        case .value(let value): list = value
        case .refusal(let answer): return answer
        }
        let reminder = EKReminder(eventStore: NativeEventStore.shared)
        reminder.calendar = list
        reminder.title = title
        reminder.notes = arguments.string("notes")
        if let text = arguments.string("due") {
            guard let due = NativeDate.parse(text) else {
                return nativeFailure("due is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T09:00:00+08:00.")
            }
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: due)
        }
        if let priority = arguments.string("priority") {
            switch priority.lowercased() {
            case "high": reminder.priority = 1
            case "medium": reminder.priority = 5
            case "low": reminder.priority = 9
            case "none": reminder.priority = 0
            default: return nativeFailure("priority is none, low, medium or high; not \(priority).")
            }
        }
        do {
            try NativeEventStore.shared.save(reminder, commit: true)
        } catch {
            return nativeFailure("Reminders could not save the reminder: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "reminders create")
        return nativeAnswer("Created:\n" + line(reminder))
    }

    private static func complete(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let id = arguments.string("id") else {
            return nativeFailure("complete needs the id of the reminder, as an earlier answer gave it.")
        }
        guard let reminder = reminder(with: id) else {
            return nativeFailure("There is no reminder with id \(id). Call items for the current ids.")
        }
        reminder.isCompleted = true
        reminder.completionDate = Date()
        do {
            try NativeEventStore.shared.save(reminder, commit: true)
        } catch {
            return nativeFailure("Reminders could not save the reminder: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "reminders complete")
        return nativeAnswer("Completed:\n" + line(reminder))
    }

    private static func delete(_ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        guard let id = arguments.string("id") else {
            return nativeFailure("delete needs the id of the reminder, as an earlier answer gave it.")
        }
        guard let reminder = reminder(with: id) else {
            return nativeFailure("There is no reminder with id \(id). Call items for the current ids.")
        }
        let summary = line(reminder)
        do {
            try NativeEventStore.shared.remove(reminder, commit: true)
        } catch {
            return nativeFailure("Reminders could not remove the reminder: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "reminders delete")
        return nativeAnswer("Deleted:\n" + summary)
    }

    private static func fetch(_ predicate: NSPredicate) async -> [EKReminder] {
        await withCheckedContinuation { continuation in
            NativeEventStore.shared.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders ?? [])
            }
        }
    }

    private static func reminder(with id: String) -> EKReminder? {
        NativeEventStore.shared.calendarItem(withIdentifier: id) as? EKReminder
    }

    private static func matching(_ title: String) -> EKCalendar? {
        NativeEventStore.shared.calendars(for: .reminder).first {
            $0.title.compare(title, options: .caseInsensitive) == .orderedSame
        }
    }

    private static func listForNewReminder(named title: String?) -> NativePick<EKCalendar> {
        if let title {
            guard let list = matching(title) else {
                return .refusal(nativeFailure("There is no reminder list titled \(title). Call lists to see the titles."))
            }
            return .value(list)
        }
        if let list = NativeEventStore.shared.defaultCalendarForNewReminders() {
            return .value(list)
        }
        guard let list = NativeEventStore.shared.calendars(for: .reminder).first else {
            return .refusal(nativeFailure("There is no reminder list on this iPhone."))
        }
        return .value(list)
    }

    private static func dueDate(_ reminder: EKReminder) -> Date? {
        guard let components = reminder.dueDateComponents else { return nil }
        return Calendar.current.date(from: components)
    }

    private static func line(_ reminder: EKReminder) -> String {
        var parts = [reminder.title ?? "(untitled)"]
        if let due = dueDate(reminder) {
            parts.append("due \(NativeDate.text(due))")
        }
        parts.append(reminder.calendar.title)
        switch reminder.priority {
        case 1: parts.append("high")
        case 5: parts.append("medium")
        case 9: parts.append("low")
        default: break
        }
        if reminder.isCompleted { parts.append("completed") }
        parts.append("id \(reminder.calendarItemIdentifier)")
        return "- " + parts.joined(separator: " · ")
    }
}
