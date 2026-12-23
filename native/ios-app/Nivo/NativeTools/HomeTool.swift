import Foundation
import HomeKit
import NivoCore

/// The owner's Home through HomeKit: their homes and accessories, a switch, light or thermostat
/// setting, and a scene, as data instead of through the Home app's screens.
///
/// HomeKit answers through `HMHomeManager` on the main queue and never says why it is silent, so a
/// manager that has not answered within a few seconds is reported as no home data rather than waited
/// on forever.
@MainActor
enum HomeTool {
    static let name = "home"

    static let spec = ToolSpec(
        name: name,
        description: "The owner's own Home, through the system Home permission. action homes lists the homes on this iPhone; accessories lists each home's accessories with their room, whether they answer, and their switch, brightness or temperature; set turns one accessory on or off, or sets its brightness (0 to 100) or target temperature (Celsius) by name, in the home named by home when there are several; scene runs a scene by name. Only act when the owner asked for that accessory or scene; never guess which one they meant when two share a name.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["homes", "accessories", "set", "scene"]],
            "home": ["type": "string", "description": "A home name from homes; the only home unless there are several."],
            "accessory": ["type": "string", "description": "set: the accessory's name as accessories shows it."],
            "on": ["type": "boolean", "description": "set: true turns the accessory on, false off."],
            "brightness": ["type": "integer", "minimum": 0, "maximum": 100, "description": "set: a light's brightness in percent."],
            "temperature": ["type": "number", "description": "set: a thermostat's target temperature in Celsius."],
            "scene": ["type": "string", "description": "scene: the scene's name as the Home app shows it."],
        ], ["action"]))

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("home needs an action: homes, accessories, set or scene.")
        }
        switch action {
        case "homes", "accessories", "set", "scene": break
        default:
            return nativeFailure("home has no action named \(action). Use homes, accessories, set or scene.")
        }
        let manager = await HomeHub.shared.ready()
        guard HomeHub.shared.answered else {
            return nativeFailure("Home did not answer within a few seconds. This build's signature may not carry the Home capability, or the Home app has not been set up on this iPhone.")
        }
        let homes = manager.homes
        guard !homes.isEmpty else {
            return nativeAnswer("No home is set up in the Home app on this iPhone.")
        }
        switch action {
        case "homes": return self.homes(homes)
        case "accessories": return self.accessories(homes, arguments)
        case "set": return await set(homes, arguments)
        default: return await scene(homes, arguments)
        }
    }

    private static func homes(_ homes: [HMHome]) -> NivoCore.ToolAnswer {
        let lines = homes.map { home -> String in
            var parts = [home.name, "\(home.rooms.count) room\(home.rooms.count == 1 ? "" : "s")", "\(home.accessories.count) accessor\(home.accessories.count == 1 ? "y" : "ies")", "\(home.actionSets.count) scene\(home.actionSets.count == 1 ? "" : "s")"]
            if home == HomeHub.shared.manager?.primaryHome { parts.append("primary") }
            return "- " + parts.joined(separator: " · ")
        }
        return nativeAnswer("Homes:\n" + lines.joined(separator: "\n"))
    }

    private static func accessories(_ homes: [HMHome], _ arguments: NativeArguments) -> NivoCore.ToolAnswer {
        let chosen: [HMHome]
        switch homeNamed(homes, arguments) {
        case .value(let home): chosen = [home]
        case .refusal(let answer): return answer
        }
        var lines: [String] = []
        for home in chosen {
            lines.append("\(home.name):")
            let accessories = home.accessories.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            guard !accessories.isEmpty else {
                lines.append("- (no accessories)")
                continue
            }
            for accessory in accessories {
                lines.append("- " + line(accessory))
            }
        }
        return nativeAnswer(lines.joined(separator: "\n"))
    }

    private static func set(_ homes: [HMHome], _ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let name = arguments.string("accessory") else {
            return nativeFailure("set needs an accessory name, as accessories shows it.")
        }
        let home: HMHome
        switch homeNamed(homes, arguments) {
        case .value(let value): home = value
        case .refusal(let answer): return answer
        }
        let matches = home.accessories.filter { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
        guard let accessory = matches.first else {
            return nativeFailure("There is no accessory named \(name) in \(home.name). Call accessories for the names.")
        }
        guard matches.count == 1 else {
            return nativeFailure("\(matches.count) accessories are named \(name); ask the owner which room's one they mean.")
        }
        let on = arguments.bool("on")
        let brightness = arguments.int("brightness")
        let temperature = arguments.double("temperature")
        guard on != nil || brightness != nil || temperature != nil else {
            return nativeFailure("set needs on, brightness or temperature.")
        }
        var writes: [(HMCharacteristic, Any, String)] = []
        if let on {
            guard let characteristic = characteristic(in: accessory, ofType: HMCharacteristicTypePowerState) else {
                return nativeFailure("\(name) has no on and off. Call accessories to see what it can do.")
            }
            writes.append((characteristic, on, on ? "on" : "off"))
        }
        if let brightness {
            guard (0...100).contains(brightness) else {
                return nativeFailure("brightness is 0 to 100, not \(brightness).")
            }
            guard let characteristic = characteristic(in: accessory, ofType: HMCharacteristicTypeBrightness) else {
                return nativeFailure("\(name) has no brightness. Call accessories to see what it can do.")
            }
            writes.append((characteristic, brightness, "\(brightness) percent"))
        }
        if let temperature {
            guard (-30...50).contains(temperature) else {
                return nativeFailure("That target temperature is outside -30 to 50 °C.")
            }
            guard let characteristic = characteristic(in: accessory, ofType: HMCharacteristicTypeTargetTemperature) else {
                return nativeFailure("\(name) has no target temperature. Call accessories to see what it can do.")
            }
            writes.append((characteristic, temperature, String(format: "%.1f °C", temperature)))
        }
        for (characteristic, value, description) in writes {
            do {
                try await characteristic.writeValue(value)
            } catch {
                return nativeFailure("\(name) did not take \(description): \(error.localizedDescription)")
            }
        }
        AppLog.shared.add("native", "home set")
        let done = writes.map { $0.2 }.joined(separator: ", ")
        return nativeAnswer("Set \(name) in \(home.name): \(done).")
    }

    private static func scene(_ homes: [HMHome], _ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let name = arguments.string("scene") else {
            return nativeFailure("scene needs the scene's name, as the Home app shows it.")
        }
        let home: HMHome
        switch homeNamed(homes, arguments) {
        case .value(let value): home = value
        case .refusal(let answer): return answer
        }
        guard let set = home.actionSets.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) else {
            let names = home.actionSets.map(\.name).sorted()
            return nativeFailure("There is no scene named \(name) in \(home.name). Scenes here: \(names.isEmpty ? "none" : names.joined(separator: ", ")).")
        }
        do {
            try await home.executeActionSet(set)
        } catch {
            return nativeFailure("The scene \(set.name) did not run: \(error.localizedDescription)")
        }
        AppLog.shared.add("native", "home scene")
        return nativeAnswer("Ran the scene \(set.name) in \(home.name).")
    }

    private static func homeNamed(_ homes: [HMHome], _ arguments: NativeArguments) -> NativePick<HMHome> {
        guard let name = arguments.string("home") else {
            guard homes.count == 1, let only = homes.first else {
                let names = homes.map(\.name).sorted().joined(separator: ", ")
                return .refusal(nativeFailure("There are several homes (\(names)). Say which home with home."))
            }
            return .value(only)
        }
        guard let home = homes.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) else {
            let names = homes.map(\.name).sorted().joined(separator: ", ")
            return .refusal(nativeFailure("There is no home named \(name). Homes here: \(names)."))
        }
        return .value(home)
    }

    private static func characteristic(in accessory: HMAccessory, ofType type: String) -> HMCharacteristic? {
        for service in accessory.services {
            if let match = service.characteristics.first(where: {
                $0.characteristicType == type && $0.properties.contains(HMCharacteristicPropertyWritable)
            }) {
                return match
            }
        }
        return nil
    }

    private static func line(_ accessory: HMAccessory) -> String {
        var parts = [accessory.name]
        if let room = accessory.room?.name { parts.append(room) }
        parts.append(accessory.isReachable ? "answers" : "not answering")
        for (type, label) in [(HMCharacteristicTypePowerState, "on"), (HMCharacteristicTypeBrightness, "brightness"), (HMCharacteristicTypeTargetTemperature, "target")] {
            guard let characteristic = characteristic(in: accessory, ofType: type), let value = characteristic.value else { continue }
            switch type {
            case HMCharacteristicTypePowerState:
                parts.append("\(label) \(value as? Bool == true ? "on" : "off")")
            case HMCharacteristicTypeBrightness:
                parts.append("\(label) \(value as? Int ?? 0) percent")
            default:
                let number = value as? Double ?? (value as? NSNumber)?.doubleValue ?? 0
                parts.append(String(format: "%@ %.1f °C", label, number))
            }
        }
        return "- " + parts.joined(separator: " · ")
    }
}

/// Holds the one `HMHomeManager` for the app and waits for its first answer. HomeKit prompts for its
/// permission when the manager is made, which happens on the first home tool call, never at launch.
@MainActor
final class HomeHub: NSObject, HMHomeManagerDelegate {
    static let shared = HomeHub()

    private(set) var manager: HMHomeManager?
    /// Whether the manager has reported something, even an empty list: a manager that never reports
    /// is the one case that means Home is not answering at all.
    private(set) var answered = false

    func ready(timeout: TimeInterval = 8) async -> HMHomeManager {
        let start = Date()
        if manager == nil {
            let manager = HMHomeManager()
            manager.delegate = self
            self.manager = manager
            let deadline = Date().addingTimeInterval(timeout)
            while !answered && Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return manager
        }
        let manager = manager!
        let deadline = Date().addingTimeInterval(max(0, timeout - Date().timeIntervalSince(start)))
        while !answered && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return manager
    }

    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in self.answered = true }
    }
}
