import Foundation
import HealthKit
import NivoCore

/// The owner's Health data through HealthKit: a summary of today and of the last day, and the two
/// writes the app used to reach by tapping Health (water, weight). HealthKit never says whether a
/// read was refused, so a type that answers nothing is reported as no data, with the permission
/// pointed at rather than guessed.
@MainActor
enum HealthTool {
    static let name = "health"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's own Health data, through the system Health permission. action summary answers today's steps and water, the latest heart rate and weight, and sleep over the last 24 hours; log adds water (metric water, amount in millilitres unless unit is l) or weight (metric weight, amount in kilograms unless unit is lb) at date or now. The first call asks for the Health permission. Read the owner's request for the amount and the metric; never invent either. A build whose signature cannot carry Health — a free Apple ID — answers summary from health.txt, which a Shortcut writes into Nivo's folder, and cannot log at all.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["summary", "log"]],
            "metric": ["type": "string", "enum": ["water", "weight"]],
            "amount": ["type": "number", "minimum": 0, "description": "log: how much, in the unit's own measure."],
            "unit": ["type": "string", "enum": ["ml", "l", "kg", "lb"], "description": "ml for water, kg for weight unless the owner said otherwise."],
            "date": ["type": "string", "description": "log: ISO 8601; now unless given."],
        ], ["action"]))

    static let store = HKHealthStore()

    private static let steps = HKQuantityType.quantityType(forIdentifier: .stepCount)!
    private static let heartRate = HKQuantityType.quantityType(forIdentifier: .heartRate)!
    static let water = HKQuantityType.quantityType(forIdentifier: .dietaryWater)!
    private static let weight = HKQuantityType.quantityType(forIdentifier: .bodyMass)!
    private static let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!

    static var readTypes: Set<HKObjectType> { [steps, heartRate, water, weight, sleep] }
    static var shareTypes: Set<HKSampleType> { [water, weight] }

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("health needs an action: summary or log.")
        }
        switch action {
        case "summary", "log": break
        default:
            return nativeFailure("health has no action named \(action). Use summary or log.")
        }
        guard HKHealthStore.isHealthDataAvailable(),
              !NativePermissionMemory.wasToldMissingCapability(.health) else {
            // HealthKit is out of reach: no health data on this device, or a signature that cannot
            // carry it (a free Apple ID). The shortcut's file is then the only source there is.
            return answerFromShortcut(action)
        }
        do {
            // Ask only when a sheet is still owed; otherwise iOS answers nothing and the read below
            // reports what it found.
            let owed = try await store.statusForAuthorizationRequest(toShare: shareTypes, read: readTypes)
            if owed == .shouldRequest {
                try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
                AppLog.shared.add("health", "asked for read and write access")
            }
        } catch {
            AppLog.shared.add("health", "authorization: \(error.localizedDescription)")
            if nativeMissingCapability(error) {
                NativePermissionMemory.markToldMissingCapability(.health)
                // A shortcut may already have put the numbers where Nivo can read them, so the first
                // summary after this refusal answers from there instead of only explaining itself.
                if HealthFile.snapshot() != nil { return answerFromShortcut(action) }
                let capability = "com.apple.developer.healthkit"
                return nativeFailure("This build's signature has no Health capability (\(capability)), so iOS does not ask for Health access and Nivo cannot read or add any. Sign Nivo with a profile that includes Health, then try again.")
            }
            return nativeFailure("Nivo could not open Health: \(error.localizedDescription)")
        }
        return action == "summary" ? await summary() : await log(arguments)
    }

    /// HealthKit is out of reach on this signing, so the shortcut's file answers instead. It can
    /// only be read: writing needs HealthKit, which is exactly what is missing.
    private static func answerFromShortcut(_ action: String) -> NivoCore.ToolAnswer {
        guard action == "summary" else {
            return nativeFailure(HealthFileAnswer.cannotWrite)
        }
        guard let snapshot = HealthFile.snapshot() else {
            AppLog.shared.add("health", "no health.txt from the shortcut")
            return nativeFailure(HealthFileAnswer.noFile)
        }
        AppLog.shared.add("health", "summary from the shortcut's health.txt")
        return nativeAnswer(HealthFileAnswer.summary(snapshot))
    }

    private static func summary() async -> NivoCore.ToolAnswer {
        let now = Date()
        let start = NativeDate.startOfToday(now)
        let stepCount = await sum(steps, from: start, to: now, unit: .count())
        let waterLitres = await sum(water, from: start, to: now, unit: .liter())
        let heart = await latest(heartRate) as? HKQuantitySample
        let bodyMass = await latest(weight) as? HKQuantitySample
        let slept = await asleepSeconds(from: now.addingTimeInterval(-86_400), to: now)

        var lines = ["Health summary (\(NativeDate.text(now))):"]
        lines.append("- Steps today: " + (stepCount.map { "\(Int($0.rounded()))" } ?? "no data"))
        lines.append("- Water today: " + (waterLitres.map { String(format: "%.0f ml", $0 * 1_000) } ?? "no data"))
        if let heart {
            let bpm = Int(heart.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())).rounded())
            lines.append("- Latest heart rate: \(bpm) bpm (\(NativeDate.text(heart.endDate)))")
        } else {
            lines.append("- Latest heart rate: no data")
        }
        if let bodyMass {
            let kg = bodyMass.quantity.doubleValue(for: .gramUnit(with: .kilo))
            lines.append("- Latest weight: " + String(format: "%.1f kg", kg) + " (\(NativeDate.text(bodyMass.endDate)))")
        } else {
            lines.append("- Latest weight: no data")
        }
        lines.append("- Sleep, last 24 hours: " + (slept > 0 ? NativeDate.duration(slept) : "no data"))
        lines.append("A line that says no data may mean none was recorded or that this app may not read it; the owner sees and changes that in the Health app under Sharing › Apps › Nivo.")
        return nativeAnswer(lines.joined(separator: "\n"))
    }

    private static func log(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let metric = arguments.string("metric")?.lowercased() else {
            return nativeFailure("log needs a metric: water or weight.")
        }
        guard let amount = arguments.double("amount"), amount > 0 else {
            return nativeFailure("log needs an amount above zero, in the unit the owner said.")
        }
        let date: Date
        if let text = arguments.string("date") {
            guard let parsed = NativeDate.parse(text) else {
                return nativeFailure("date is not a date I can read: \(text). Use ISO 8601, such as 2026-12-13T09:00:00+08:00.")
            }
            date = parsed
        } else {
            date = Date()
        }
        let type: HKQuantityType
        let quantity: HKQuantity
        let description: String
        switch metric {
        case "water":
            let litres: Double
            switch arguments.string("unit")?.lowercased() ?? "ml" {
            case "ml": litres = amount / 1_000
            case "l": litres = amount
            default: return nativeFailure("water is logged in ml or l, not \(arguments.string("unit") ?? "").")
            }
            guard (0.001...10).contains(litres) else {
                return nativeFailure("That amount of water is outside 1 ml to 10 l. Say the amount the owner gave.")
            }
            type = water
            quantity = HKQuantity(unit: .liter(), doubleValue: litres)
            description = String(format: "%.0f ml of water", litres * 1_000)
        case "weight":
            let kilograms: Double
            switch arguments.string("unit")?.lowercased() ?? "kg" {
            case "kg": kilograms = amount
            case "lb": kilograms = amount * 0.453_592_37
            default: return nativeFailure("weight is logged in kg or lb, not \(arguments.string("unit") ?? "").")
            }
            guard (20...400).contains(kilograms) else {
                return nativeFailure("That weight is outside 20 to 400 kg. Say the weight the owner gave, in kg or lb.")
            }
            type = weight
            quantity = HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kilograms)
            description = String(format: "%.1f kg", kilograms)
        default:
            return nativeFailure("health logs water or weight, not \(metric).")
        }
        let sample = HKQuantitySample(type: type, quantity: quantity, start: date, end: date)
        do {
            try await store.save(sample)
        } catch {
            return nativeFailure("Health could not save the sample: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "health log \(metric)")
        return nativeAnswer("Saved \(description) at \(NativeDate.text(date)).")
    }

    private static func sum(_ type: HKQuantityType, from: Date, to: Date, unit: HKUnit) async -> Double? {
        await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
            let query = HKStatisticsQuery(quantityType: type,
                                          quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, statistics, _ in
                continuation.resume(returning: statistics?.sumQuantity()?.doubleValue(for: unit))
            }
            store.execute(query)
        }
    }

    private static func latest(_ type: HKQuantityType) async -> HKSample? {
        await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: type,
                                      predicate: nil,
                                      limit: 1,
                                      sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, samples, _ in
                continuation.resume(returning: samples?.first)
            }
            store.execute(query)
        }
    }

    /// Seconds asleep in the window, counting only the part of each sample that falls inside it.
    private static func asleepSeconds(from: Date, to: Date) async -> TimeInterval {
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        ]
        let samples: [HKSample] = await withCheckedContinuation { continuation in
            let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: [])
            let query = HKSampleQuery(sampleType: sleep,
                                      predicate: predicate,
                                      limit: 200,
                                      sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]) { _, samples, _ in
                continuation.resume(returning: samples ?? [])
            }
            store.execute(query)
        }
        return samples.reduce(0) { total, sample in
            guard let category = sample as? HKCategorySample, asleep.contains(category.value) else { return total }
            let start = max(sample.startDate, from)
            let end = min(sample.endDate, to)
            return total + max(0, end.timeIntervalSince(start))
        }
    }
}
