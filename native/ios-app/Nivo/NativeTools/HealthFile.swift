import Foundation

/// The health numbers a Shortcut writes into Nivo's own folder.
///
/// HealthKit needs `com.apple.developer.healthkit`, which only a paid Apple Developer membership can
/// carry, so a build signed with a free Apple ID can never read Health — `requestAuthorization` is
/// refused before iOS shows anything. Shortcuts is not bound by that: it holds the Health permission
/// itself. A shortcut reads the samples the owner allows, writes `health.txt` into Nivo's Documents
/// folder (Files › On My iPhone › Nivo), and `health` answers from that file.
///
/// The file is one sample per line, a metric, its value and its date, so a Shortcut's Text action can
/// write it with a variable in the middle and no quoting to get wrong:
///
///     steps 8123 2026-12-13
///     water 1500 2026-12-13
///     sleep 25200 2026-12-13
///     heartRate 72 2026-12-13T08:00:00+08:00
///     weight 68.4 2026-12-13T07:30:00+08:00
///
/// Units are fixed, because a shortcut has no place to name them: steps and heart rate are counts,
/// water is millilitres, sleep is seconds, weight is kilograms.
enum HealthFile {
    static let name = "health.txt"

    /// Where the shortcut saves it: Nivo's Documents folder, which Files shows as On My iPhone › Nivo.
    static var url: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(name)
    }

    enum Metric: String, CaseIterable {
        case steps, water, sleep, heartRate, weight

        /// The names a shortcut may write: the owner's own words and the odd abbreviation.
        static func named(_ word: String) -> Metric? {
            switch word.lowercased() {
            case "steps", "step", "stepcount": return .steps
            case "water", "waterml", "watermillilitres", "watermilliliters": return .water
            case "sleep", "sleepseconds": return .sleep
            case "heartrate", "heart", "pulse", "bpm": return .heartRate
            case "weight", "bodyweight", "bodyMass".lowercased(): return .weight
            default: return nil
            }
        }
    }

    struct Reading: Equatable {
        var metric: Metric
        var value: Double
        var at: Date?
    }

    /// Every line this file understands. A line it does not (a header, a comment, a metric it has
    /// never heard of) is skipped, so one broken metric never loses the others.
    static func readings(in text: String) -> [Reading] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2, let metric = Metric.named(words[0]),
                  let value = Double(words[1].replacingOccurrences(of: ",", with: ".")) else { return nil }
            return Reading(metric: metric, value: value, at: words.count > 2 ? NativeDate.parse(words[2]) : nil)
        }
    }

    struct Snapshot {
        var readings: [Reading]
        /// When the shortcut last saved the file.
        var writtenAt: Date?

        func value(_ metric: Metric) -> Reading? {
            readings.last { $0.metric == metric }
        }
    }

    static func snapshot(now: Date = Date()) -> Snapshot? {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let written = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let readings = readings(in: text)
        guard !readings.isEmpty else { return nil }
        return Snapshot(readings: readings, writtenAt: written)
    }

    /// Minutes since the shortcut last saved, for the "how fresh is this" sentence.
    static func age(of snapshot: Snapshot, now: Date = Date()) -> TimeInterval? {
        snapshot.writtenAt.map { now.timeIntervalSince($0) }
    }

    static let template = """
        steps 8123 2026-12-13
        water 1500 2026-12-13
        sleep 25200 2026-12-13
        heartRate 72 2026-12-13T08:00:00+08:00
        weight 68.4 2026-12-13T07:30:00+08:00
        """

    /// How old the file may be before the answer warns that the shortcut stopped running.
    static let staleAfter: TimeInterval = 48 * 3_600
}

/// The wording `health` uses when the answer comes from the shortcut's file rather than HealthKit.
@MainActor
enum HealthFileAnswer {
    static func summary(_ snapshot: HealthFile.Snapshot, now: Date = Date()) -> String {
        let day = NativeDate.startOfToday(now)
        var lines = ["Health summary (\(NativeDate.text(now))), read from the Nivo Health shortcut's file:"]
        lines.append(step(steps: snapshot.value(.steps), day: day))
        lines.append(water(snapshot.value(.water), day: day))
        lines.append(heart(snapshot.value(.heartRate)))
        lines.append(weight(snapshot.value(.weight)))
        lines.append(sleep(snapshot.value(.sleep), day: day))
        lines.append(freshness(snapshot, now: now))
        return lines.joined(separator: "\n")
    }

    private static func step(steps: HealthFile.Reading?, day: Date) -> String {
        guard let steps else { return "- Steps today: no data" }
        let suffix = steps.at.map { " (\(NativeDate.text($0)))" } ?? ""
        let today = steps.at.map { $0 >= day } ?? true
        return (today ? "- Steps today: " : "- Steps, latest: ") + "\(Int(steps.value.rounded()))" + suffix
    }

    private static func water(_ water: HealthFile.Reading?, day: Date) -> String {
        guard let water else { return "- Water today: no data" }
        let suffix = water.at.map { " (\(NativeDate.text($0)))" } ?? ""
        let today = water.at.map { $0 >= day } ?? true
        let text = String(format: "%.0f ml", water.value)
        return (today ? "- Water today: " : "- Water, latest: ") + text + suffix
    }

    private static func heart(_ heart: HealthFile.Reading?) -> String {
        guard let heart else { return "- Latest heart rate: no data" }
        let suffix = heart.at.map { " (\(NativeDate.text($0)))" } ?? ""
        return "- Latest heart rate: \(Int(heart.value.rounded())) bpm" + suffix
    }

    private static func weight(_ weight: HealthFile.Reading?) -> String {
        guard let weight else { return "- Latest weight: no data" }
        let suffix = weight.at.map { " (\(NativeDate.text($0)))" } ?? ""
        return "- Latest weight: " + String(format: "%.1f kg", weight.value) + suffix
    }

    private static func sleep(_ sleep: HealthFile.Reading?, day: Date) -> String {
        guard let sleep else { return "- Sleep, last 24 hours: no data" }
        let suffix = sleep.at.map { " (\(NativeDate.text($0)))" } ?? ""
        return "- Sleep, last 24 hours: " + NativeDate.duration(sleep.value) + suffix
    }

    /// The file is only as fresh as the last time the shortcut ran; saying so is what keeps a stale
    /// number from being read as today's.
    static func freshness(_ snapshot: HealthFile.Snapshot, now: Date = Date()) -> String {
        guard let written = snapshot.writtenAt else {
            return "The file carries no save time, so its age is unknown. Have the shortcut save it again."
        }
        let age = max(0, now.timeIntervalSince(written))
        if age > HealthFile.staleAfter {
            let days = Int((age / 86_400).rounded(.down))
            return "The shortcut last saved this file \(days) days ago, so these numbers are old. Run it again, or add an automation that runs it every morning."
        }
        let minutes = Int((age / 60).rounded())
        let when = minutes < 60 ? "\(minutes) min ago" : (minutes < 1_440 ? "\(minutes / 60) h ago" : "\(minutes / 1_440) d ago")
        return "The shortcut saved this file \(when). HealthKit itself is not available to this build's signature, so these numbers come from the shortcut."
    }

    /// What to do when the file is missing or when the owner asks to write data.
    static let noFile = """
        This build cannot read Health directly: either this iPhone has no Health data, or the signature lacks com.apple.developer.healthkit, which needs a paid Apple Developer membership. No health.txt written by a shortcut was found either.

        Set it up once: create a shortcut that reads the health samples you allow and saves health.txt into Nivo's folder (Files › On My iPhone › Nivo). Settings › Connectors › System Permissions has the steps, and a template you can copy.
        """

    static let cannotWrite = """
        This build's signature cannot write to Health (com.apple.developer.healthkit needs a paid Apple Developer membership), so water and weight cannot be logged from here.

        Add them in the Health app, or make a shortcut that logs them and run it from Shortcuts.
        """
}
