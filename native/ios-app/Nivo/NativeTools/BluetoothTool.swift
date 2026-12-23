import CoreBluetooth
import Foundation
import NivoCore

/// The Bluetooth radios near this iPhone, through CoreBluetooth: whether Bluetooth is on, and a
/// short scan of the named devices around it. A scan needs the system Bluetooth permission, which
/// the first call asks for. Nothing is connected, paired or written to.
@MainActor
enum BluetoothTool {
    static let name = "bluetooth"

    static let spec = ToolSpec(
        name: name,
        description: "This iPhone's Bluetooth, through the system Bluetooth permission. action state answers whether Bluetooth is on and whether Nivo may use it; scan listens for nearby devices for a few seconds (seconds, 5 unless the owner asks for another number, at most 15) and answers the named ones by signal strength. Scanning never connects to a device or pairs with it.",
        schema: nativeObject([
            "action": ["type": "string", "enum": ["state", "scan"]],
            "seconds": ["type": "integer", "minimum": 1, "maximum": 15, "description": "scan: how long to listen."],
        ], ["action"]))

    static func perform(_ arguments: NativeArguments) async -> NivoCore.ToolAnswer {
        guard let action = arguments.action else {
            return nativeFailure("bluetooth needs an action: state or scan.")
        }
        switch action {
        case "state", "scan": break
        default:
            return nativeFailure("bluetooth has no action named \(action). Use state or scan.")
        }
        let state = await BluetoothRadio.shared.ready()
        switch state {
        case .poweredOn:
            break
        case .unauthorized:
            return nativeFailure("Bluetooth access is off for Nivo. The owner can allow it in Settings › Apps › Nivo › Bluetooth, then ask again.")
        case .poweredOff:
            return nativeFailure("Bluetooth is off on this iPhone. Ask the owner to turn it on in Settings › Bluetooth, then try again.")
        case .unsupported:
            return nativeFailure("This iPhone does not support Bluetooth, so there is nothing to scan for.")
        case .resetting:
            return nativeFailure("The Bluetooth radio is resetting. Try again in a moment.")
        default:
            return nativeFailure("Bluetooth has not reported its state yet. Try again in a moment.")
        }
        guard action == "scan" else {
            return nativeAnswer("Bluetooth is on, and Nivo may use it.")
        }
        let seconds = min(max(arguments.int("seconds") ?? 5, 1), 15)
        let devices = await BluetoothRadio.shared.scan(seconds: TimeInterval(seconds))
        guard !devices.isEmpty else {
            return nativeAnswer("No named Bluetooth device answered in \(seconds) seconds. Some devices stay quiet unless an app asks for their service, and unnamed ones are left out.")
        }
        var lines = ["Bluetooth devices near this iPhone (\(seconds) seconds):"]
        lines.append(contentsOf: devices.map { "- \($0.name) · signal \($0.rssi) dBm" })
        lines.append("Signal is the strength heard, not the distance. Nothing was connected or paired.")
        return nativeAnswer(lines.joined(separator: "\n"))
    }
}

/// Holds the one `CBCentralManager` and the devices a scan heard. The manager is made on the first
/// call, so the app does not touch Bluetooth until the owner's task needs it.
@MainActor
final class BluetoothRadio: NSObject, CBCentralManagerDelegate {
    static let shared = BluetoothRadio()

    struct Found {
        var name: String
        var rssi: Int
    }

    private var central: CBCentralManager?
    private(set) var state: CBManagerState = .unknown
    private var found: [UUID: Found] = [:]

    func ready(timeout: TimeInterval = 8) async -> CBManagerState {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: true])
        }
        let deadline = Date().addingTimeInterval(timeout)
        while state == .unknown && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return state
    }

    /// Hearing, not connecting: the radio listens for `seconds`, then stops.
    func scan(seconds: TimeInterval) async -> [Found] {
        guard let central, central.state == .poweredOn else { return [] }
        found = [:]
        central.scanForPeripherals(withServices: nil, options: nil)
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        central.stopScan()
        return found.values.sorted { $0.rssi > $1.rssi }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let next = central.state
        Task { @MainActor in self.state = next }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        // 127 is the placeholder CoreBluetooth uses when it has no signal reading; RSSI is negative.
        let rssi = RSSI.intValue
        guard rssi < 0, rssi != 127 else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard let name = (advertised?.isEmpty == false ? advertised : peripheral.name), !name.isEmpty else { return }
        let id = peripheral.identifier
        Task { @MainActor in self.found[id] = Found(name: name, rssi: rssi) }
    }
}
